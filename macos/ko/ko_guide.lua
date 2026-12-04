-- Build guide (가이드) for Path of Building PoE2, Korean edition.
--
-- Reads the game's own build planner files (*.build, JSON, as exported by
-- maxroll and other planners for the in-game build guide) from ~/Downloads
-- or <user dir>/guides. Each file is one stage of a guide (Campaign, Early
-- Mapping, ...); passives come in allocation order, skills/supports and gear
-- with level ranges. From the character's level the guide shows, inside PoB:
--   * numbered badges on the passive tree: green = take now, grey = next,
--     red = allocated but not in this stage of the guide
--   * a panel with the skills/supports for this level and gear priorities
--   * PoB tree / skill / item sets ("가이드 · …") to browse with PoB's tabs
-- No AI is needed for this; the AI coach gets the same data as context.

local dir = ...
local s_format, s_find, s_match, s_gsub, s_sub = string.format, string.find, string.match, string.gsub, string.sub
local t_insert, t_concat = table.insert, table.concat
local m_max, m_min, m_floor = math.max, math.min, math.floor

local G = {
	groups = nil,      -- list of { key, name, link, ascendancy, stages = { ... } }
	group = nil,       -- active group
	stagePick = {},    -- startLevel -> stage index chosen by the user
	stageManual = nil, -- stage index forced by the user
	showOnTree = true,
	status = "",
}
_G.PoBKoreanGuide = G

local PREFIX = "가이드 ·"
local userDir = os.getenv("POB_MAC_USER_DIR")
local home = os.getenv("HOME")

local function T(s)
	if type(s) ~= "string" then return tostring(s) end
	return (_G.PoBKorean and _G.PoBKorean.translate(s)) or s
end

local make
local function getMake()
	if make then return make end
	make = function(className, ...)
		local cls = common.classes[className]
		if not cls then pcall(LoadModule, "Classes/" .. className) cls = common.classes[className] end
		if cls and rawget(cls, className) then
			local obj = new(className)
			local r = obj[className](obj, ...)
			return r or obj
		end
		return new(className, ...)
	end
	return make
end

-- Stage names as planners write them; anything else is shown as is.
local STAGE_KO = {
	["Campaign"] = "캠페인", ["Early Mapping"] = "초반 맵핑", ["Mid Mapping"] = "중반 맵핑",
	["Late Mapping"] = "후반 맵핑", ["Endgame"] = "엔드게임", ["Leveling"] = "레벨링",
}
local function stageName(label)
	if STAGE_KO[label] then return STAGE_KO[label] end
	local w, rest = label:match("^(%a+)%s+(.+)$")
	local pre = ({ Early = "초반", Mid = "중반", Late = "후반" })[w or ""]
	if not pre then return label end
	local words = { Fire = "화염", Ice = "냉기", Cold = "냉기", Lightning = "번개", Sand = "모래", Chaos = "카오스", Minion = "소환수", Mapping = "맵핑", Bossing = "보스" }
	rest = rest:gsub("(%a+)", function(w2) return words[w2] or (w2 == "and" and "·") or w2 end):gsub(" · ", "·")
	return pre .. " " .. rest
end

local function currentBuild() return main and main.modes and main.modes.BUILD end

-- Planner markup: "<b>{<m>{text}}", "<rgb(1, 2, 3)>{text}" -> "text"
local function strip(s)
	if type(s) ~= "string" then return "" end
	s = s:gsub("\r", "")
	for _ = 1, 6 do
		local n
		s, n = s:gsub("<[^<>{}]*>(%b{})", function(b) return b:sub(2, -2) end)
		if n == 0 then break end
	end
	return s
end

-- ---------------------------------------------------------------- data

local passiveIds
local function loadPassiveIds()
	if passiveIds then return passiveIds end
	for _, p in ipairs({ userDir and (userDir .. "/ko_data/passive_ids.lua"), dir and (dir .. "data/passive_ids.lua") }) do
		local chunk = p and loadfile(p)
		if chunk then
			local ok, t = pcall(chunk)
			if ok and type(t) == "table" and next(t) then passiveIds = t return t end
		end
	end
	return nil
end

local function listFiles(pattern)
	local out = {}
	if type(NewFileSearch) ~= "function" then return out end
	local h = NewFileSearch(pattern)
	while h do
		t_insert(out, { name = h:GetFileName(), mod = h.GetFileModifiedTime and h:GetFileModifiedTime() or 0 })
		if not h:NextFile() then break end
	end
	return out
end

local function readJson(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local txt = f:read("*a")
	f:close()
	local ok, d = pcall(require("dkjson").decode, txt)
	if ok and type(d) == "table" and type(d.passives) == "table" then return d end
end

local function stageFrom(d, path)
	local s = { path = path, raw = d }
	local nm = tostring(d.name or path)
	s.guideName, s.label = nm:match("^(.-)%s+%-%s+(.+)$")
	s.guideName = s.guideName or nm
	s.label = s.label or nm
	s.ascendancy = d.ascendancy
	s.link = d.link
	s.startLevel = 100
	s.passives = {}
	local seen = {}
	for _, p in ipairs(d.passives) do
		if type(p.id) == "string" and not seen[p.id] then
			seen[p.id] = true
			local li = p.level_interval or { 1, 100 }
			s.startLevel = m_min(s.startLevel, tonumber(li[1]) or 1)
			-- "Option: <rgb(r, g, b)>{Attribute} is recommended" -> which attribute
			local attr
			local r, g, b = tostring(p.additional_text or ""):match("Option:.-<rgb%((%d+),%s*(%d+),%s*(%d+)%)>{Attribute}")
			if r then
				r, g, b = tonumber(r), tonumber(g), tonumber(b)
				attr = (r > g and r > b) and "힘" or (b > r and b >= g) and "지능" or (g > r and g > b) and "민첩" or nil
			end
			t_insert(s.passives, { id = p.id, note = strip(p.additional_text), attr = attr })
		end
	end
	if #s.passives == 0 then s.startLevel = 1 end
	s.skills = d.skills or {}
	s.gear = d.inventory_slots or {}
	return s
end

function G.Scan()
	local found = {}
	local dirs = {}
	if home then t_insert(dirs, home .. "/Downloads/") end
	if userDir then
		t_insert(dirs, userDir .. "/guides/")
		if MakeDir then pcall(MakeDir, userDir .. "/guides") end
	end
	local groups, byKey = {}, {}
	for _, d in ipairs(dirs) do
		for _, f in ipairs(listFiles(d .. "*.build")) do
			local data = readJson(d .. f.name)
			if data then
				local st = stageFrom(data, d .. f.name)
				local key = st.link or st.guideName
				local g = byKey[key]
				if not g then
					g = { key = key, name = st.guideName, link = st.link, ascendancy = st.ascendancy, stages = {}, mod = 0 }
					byKey[key] = g
					t_insert(groups, g)
				end
				-- same stage in two folders: keep one
				local dup = false
				for _, o in ipairs(g.stages) do if o.label == st.label then dup = true end end
				if not dup then t_insert(g.stages, st) end
				g.mod = m_max(g.mod, f.mod or 0)
			end
		end
	end
	for _, g in ipairs(groups) do
		table.sort(g.stages, function(a, b)
			if a.startLevel ~= b.startLevel then return a.startLevel < b.startLevel end
			return a.label < b.label
		end)
	end
	table.sort(groups, function(a, b) return a.mod > b.mod end)
	G.groups = groups
	return groups
end

local function saveChoice()
	if not userDir or not G.group then return end
	local f = io.open(userDir .. "/ko_guide_active.txt", "w")
	if f then f:write(G.group.key) f:close() end
end

local function loadChoice()
	if not userDir then return nil end
	local f = io.open(userDir .. "/ko_guide_active.txt", "r")
	if not f then return nil end
	local k = f:read("*l")
	f:close()
	return k
end

function G.Use(group)
	G.group = group
	G.stageManual = nil
	G.cache = nil
	saveChoice()
end

function G.Init()
	if G.inited then return end
	G.inited = true
	G.Scan()
	local want = loadChoice()
	for _, g in ipairs(G.groups or {}) do
		if g.key == want then G.group = g end
	end
	-- nothing chosen yet: use the newest guide found
	if not G.group and not want and G.groups and G.groups[1] then G.Use(G.groups[1]) end
end

-- ---------------------------------------------------------------- level logic

local function charLevel(build) return tonumber(build and build.characterLevel) or 1 end

-- Run fn with the stage chosen by level (a stage tab opened for a look must
-- not change to-dos, the filter or the AI context)
function G.WithAutoStage(fn, ...)
	local saved = G.stageManual
	G.stageManual = nil
	local r = { pcall(fn, ...) }
	G.stageManual = saved
	if not r[1] then error(r[2], 0) end
	return unpack(r, 2)
end

-- Level used to show a stage: a later stage picked by hand is previewed at
-- its own starting level
local function viewLevel(build, stage)
	local lvl = charLevel(build)
	if G.stageManual and stage and stage.startLevel and stage.startLevel > lvl then return stage.startLevel end
	return lvl
end
G.ViewLevel = viewLevel

local function availablePoints(build)
	local extra = build.calcsTab and build.calcsTab.mainOutput and build.calcsTab.mainOutput.ExtraPoints or 0
	return m_max(0, charLevel(build) - 1 + (tonumber(extra) or 0))
end

function G.Stage(build)
	local g = G.group
	if not g or #g.stages == 0 then return nil end
	if G.stageManual and g.stages[G.stageManual] then return g.stages[G.stageManual], G.stageManual end
	local lvl = charLevel(build)
	local pick, idx = g.stages[1], 1
	for i, s in ipairs(g.stages) do
		if s.startLevel <= lvl then
			if s.startLevel ~= pick.startLevel then pick, idx = s, i end
		end
	end
	-- alternatives starting at the same level: user's choice, else first
	local want = G.stagePick[pick.startLevel]
	if want and g.stages[want] and g.stages[want].startLevel == pick.startLevel then return g.stages[want], want end
	return pick, idx
end

-- Ordered guide steps resolved to tree nodes of the current spec.
-- Each step: { node, step (1-based over regular points), asc, note, now }
function G.Steps(build)
	local spec = build and build.spec
	local stage = G.Stage(build)
	local ids = loadPassiveIds()
	if not spec or not stage or not ids then return {}, stage end
	local key = tostring(stage.path) .. "|" .. tostring(spec) .. "|" .. charLevel(build) .. "|" .. tostring(build.outputRevision or "")
	if G.cache and G.cache.key == key then return G.cache.steps, stage, G.cache.missing end
	local steps, missing = {}, 0
	local n = 0
	local points = availablePoints(build)
	-- attributes whose requirement (gear, gems) is not met right now
	local out = build.calcsTab and build.calcsTab.mainOutput or {}
	local short = {}
	-- requirement = max(what is equipped now, guide gear for this stage that
	-- can be worn soon)
	local guideReq, guideWhy = { str = 0, dex = 0, int = 0 }, {}
	local lvlNow = charLevel(build)
	for _, g in ipairs(G.GearAt(stage, lvlNow)) do
		local b = build.data.itemBases[g.base]
		local rq = b and b.req
		if rq and (rq.level or 1) <= lvlNow + 5 then
			for _, k in ipairs({ "str", "dex", "int" }) do
				if (rq[k] or 0) > guideReq[k] then guideReq[k] = rq[k] guideWhy[k] = g.unique or g.base end
			end
		end
	end
	for _, a in ipairs({ { "Str", "힘", "str" }, { "Dex", "민첩", "dex" }, { "Int", "지능", "int" } }) do
		local have = tonumber(out[a[1]]) or 0
		local nowReq = tonumber(out["Req" .. a[1]]) or 0
		local req = m_max(nowReq, guideReq[a[3]])
		local gap = req - have
		if gap > 0 then
			t_insert(short, { name = a[2], gap = gap,
				src = (guideReq[a[3]] > nowReq) and (T(guideWhy[a[3]]) .. " 요구 " .. req) or ("요구 " .. req) })
		end
	end
	table.sort(short, function(x, y) return x.gap > y.gap end)
	-- ascendancy nodes count only after the trials (an ascendancy is chosen)
	local ascended = (tonumber(spec.curAscendClassId) or 0) > 0
	for _, p in ipairs(stage.passives) do
		local nodeId = ids[p.id]
		local node = nodeId and spec.nodes[nodeId]
		if node then
			local asc = node.ascendancyName ~= nil
			if not asc and node.type ~= "ClassStart" and node.type ~= "AscendClassStart" then n = n + 1 end
			local attr = p.attr
			if not attr and node.isAttribute then
				-- no choice given: the class's own attribute
				local cls = spec.curClassName or ""
				attr = ({ Sorceress = "지능", Witch = "지능", Druid = "지능", Warrior = "힘", Mercenary = "민첩", Ranger = "민첩", Huntress = "민첩", Monk = "민첩" })[cls] or "지능"
			end
			local why
			if node.isAttribute or node.dn == "Attribute" then
				why = p.attr and "가이드 추천" or "직업 주 능력치"
				-- an unmet requirement comes first (each attribute node gives 5)
				if short[1] and not node.alloc then
					attr, why = short[1].name, s_format("%s %d 부족 · %s", short[1].name, short[1].gap, short[1].src)
					short[1].gap = short[1].gap - 5
					if short[1].gap <= 0 then table.remove(short, 1) end
					table.sort(short, function(x, y) return x.gap > y.gap end)
				end
			else
				attr = nil
			end
			t_insert(steps, { node = node, step = asc and nil or n, asc = asc, note = p.note, attr = attr, why = why, now = (asc and ascended) or (not asc and n <= points) })
		else
			missing = missing + 1
		end
	end
	G.cache = { key = key, steps = steps, missing = missing }
	return steps, stage, missing
end

-- Allocated regular nodes that the current stage does not use (respec hints)
function G.OffGuide(build)
	local steps = G.Steps(build)
	if #steps == 0 then return {} end
	local inGuide = {}
	for _, s in ipairs(steps) do inGuide[s.node.id] = true end
	local out = {}
	for id, node in pairs(build.spec.allocNodes or {}) do
		if not inGuide[id] and node.type ~= "ClassStart" and node.type ~= "AscendClassStart" and not node.ascendancyName then
			t_insert(out, node)
		end
	end
	return out
end

-- Gems for this level: { { name, color, supports = { {name,color} } } }
local function gemData(build, id)
	local data = build and build.data
	if not data or not data.gems or type(id) ~= "string" then return nil end
	local g = data.gems[id] or data.gems[(id:gsub("/Gem/", "/Gems/"))]
	if not g then
		for _, gem in pairs(data.gems) do
			if gem.gameId == id then g = gem break end
		end
	end
	return g
end

local function inRange(li, lvl)
	li = li or { 1, 100 }
	return lvl >= (tonumber(li[1]) or 1) and lvl <= (tonumber(li[2]) or 100)
end

function G.SkillsAt(build, stage, lvl)
	local out = {}
	if not stage then return out end
	for _, sk in ipairs(stage.skills) do
		if inRange(sk.level_interval, lvl) then
			local gem = gemData(build, sk.id)
			local e = { name = gem and gem.name or (sk.id:match("([^/]+)$") or sk.id):gsub("^SkillGem", ""), gem = gem, supports = {} }
			for _, sup in ipairs(sk.support_skills or {}) do
				if inRange(sup.level_interval, lvl) then
					local sg = gemData(build, sup.id)
					t_insert(e.supports, { name = sg and sg.name or (sup.id:match("([^/]+)$") or sup.id):gsub("^SupportGem", ""), gem = sg })
				end
			end
			t_insert(out, e)
		end
	end
	-- first range for this stage when nothing matches (stage picked manually)
	if #out == 0 and #stage.skills > 0 and lvl < (tonumber(stage.skills[1].level_interval and stage.skills[1].level_interval[1]) or 1) then
		return G.SkillsAt(build, stage, tonumber(stage.skills[1].level_interval[1]) or 1)
	end
	return out
end

local SLOT = {
	Belt1 = "Belt", Helm1 = "Helmet", Amulet1 = "Amulet", BodyArmour1 = "Body Armour", Gloves1 = "Gloves",
	Boots1 = "Boots", Ring1 = "Ring 1", Ring2 = "Ring 2", Weapon1 = "Weapon 1", Offhand1 = "Weapon 2",
	Weapon2 = "Weapon 1 Swap", Offhand2 = "Weapon 2 Swap",
}
local function slotName(g)
	if SLOT[g.inventory_id] then return SLOT[g.inventory_id] end
	if g.inventory_id == "Flask1" then return "Flask " .. ((tonumber(g.slot_x) or 0) + 1) end
	if g.inventory_id == "Trinket1" then return "Charm " .. m_max(1, (tonumber(g.slot_x) or 2) - 1) end
	return g.inventory_id
end

-- { slot, base, unique, priority = { lines } }
function G.GearAt(stage, lvl)
	local out = {}
	if not stage then return out end
	for _, g in ipairs(stage.gear) do
		if inRange(g.level_interval, lvl) then
			local txt = strip(g.additional_text)
			local lines = {}
			for l in (txt .. "\n"):gmatch("([^\n]*)\n") do t_insert(lines, l) end
			local base = (lines[1] or ""):gsub("%s*%(%a+/?%a*%s*Base%)", ""):gsub("^%s+", ""):gsub("%s+$", "")
			local STATID = {
				["base_fire_damage_resistance_%"] = "+#% to Fire Resistance", ["base_cold_damage_resistance_%"] = "+#% to Cold Resistance",
				["base_lightning_damage_resistance_%"] = "+#% to Lightning Resistance", ["base_chaos_damage_resistance_%"] = "+#% to Chaos Resistance",
				["base_maximum_life"] = "+# to maximum Life", ["base_maximum_mana"] = "+# to maximum Mana", ["base_maximum_energy_shield"] = "+# to maximum Energy Shield",
				["base_spirit"] = "+# to Spirit", ["additional_strength"] = "+# to Strength", ["additional_dexterity"] = "+# to Dexterity",
				["additional_intelligence"] = "+# to Intelligence", ["base_movement_velocity_+%"] = "#% increased Movement Speed",
				["local_energy_shield"] = "+# to maximum Energy Shield", ["local_armour"] = "+# to Armour", ["local_evasion_rating"] = "+# to Evasion Rating",
				["local_energy_shield_+%"] = "#% increased Energy Shield", ["local_armour_+%"] = "#% increased Armour",
				["local_evasion_rating_+%"] = "#% increased Evasion Rating", ["base_spirit_from_equipment"] = "+# to Spirit",
			}
			local prio, inPrio = {}, false
			for i = 2, #lines do
				local l = lines[i]
				if l:find("Stat Priority", 1, true) then inPrio = true
				elseif inPrio and l:match("^%d+%.%s") then
					local txt = l:gsub("^%d+%.%s*", ""):gsub("^Pseudo%s+", ""):gsub("%s*%(local%)%s*$", "")
					t_insert(prio, STATID[txt] or txt)
				end
			end
			t_insert(out, { slot = slotName(g), base = base, unique = g.unique_name, priority = prio })
		end
	end
	return out
end

-- ---------------------------------------------------------------- target rolls
-- For each guide gear slot: which roll of each priority stat can drop at the
-- current area level, from PoB's affix table (data.itemMods.Item), and the
-- level where the next tier unlocks. "Farm for at least this" targets.

local function normLine(l)
	l = l:gsub("%(([%d%.]+)%-([%d%.]+)%)", "#"):gsub("[%d%.]+", "#"):gsub("^%+", ""):gsub("%s*%(local%)", "")
	return l:lower()
end

local GROUPS = {
	["#% total resistance"] = { "#% to fire resistance", "#% to cold resistance", "#% to lightning resistance" },
	["#% total elemental resistance"] = { "#% to fire resistance", "#% to cold resistance", "#% to lightning resistance" },
	["# total attributes"] = { "# to strength", "# to dexterity", "# to intelligence" },
}

local function baseWeight(mod, tags)
	for i, key in ipairs(mod.weightKey or {}) do
		if tags[key] then return mod.weightVal[i] or 0 end
	end
	return 0
end

local function rangeOf(line)
	local a, b = line:match("%(([%d%.]+)%-([%d%.]+)%)")
	if a then return tonumber(a), tonumber(b) end
	local n = line:match("([%d%.]+)")
	n = tonumber(n)
	return n, n
end

G._targetsCache = {}
function G.TargetsAt(build, stage, lvl)
	local ck = tostring(stage and stage.path) .. "|" .. tostring(lvl)
	if G._targetsCache[ck] then return G._targetsCache[ck] end
	local res = G._TargetsAtRaw(build, stage, lvl)
	if stage and build and build.data and build.data.itemMods then G._targetsCache[ck] = res end
	return res
end

function G._TargetsAtRaw(build, stage, lvl)
	local out = {}
	local data = build and build.data
	local mods = data and data.itemMods and data.itemMods.Item
	if not mods or not stage then return out end
	local ilvl = m_max(1, lvl)
	for _, g in ipairs(G.GearAt(stage, lvl)) do
		local base = data.itemBases and data.itemBases[g.base]
		if base and not g.unique and not g.slot:find("Flask") and not g.slot:find("Charm") then
			local entry = { slot = g.slot, base = g.base, baseLevel = base.req and base.req.level or 1, stats = {} }
			for i, p in ipairs(g.priority) do
				if i > 4 then break end
				local key = normLine(p:gsub("^Pseudo%s+", ""))
				local wants = GROUPS[key] or { key }
				local best, nextT
				for _, mod in pairs(mods) do
					local line = mod[1]
					if type(line) == "string" and not mod[2] and (mod.type == "Prefix" or mod.type == "Suffix") then
						local nl = normLine(line)
						for _, w in ipairs(wants) do
							if nl == w and baseWeight(mod, base.tags or {}) > 0 then
								local lo, hi = rangeOf(line)
								if (mod.level or 1) <= ilvl then
									if not best or (mod.level or 1) > best.level then best = { level = mod.level or 1, lo = lo, hi = hi } end

								elseif not nextT or (mod.level or 1) < nextT.level then
									nextT = { level = mod.level, lo = lo, hi = hi }
								end
							end
						end
					end
				end
				-- per alternative, keep the highest tier that can drop
				local alts = {}
				for _, mod in pairs(mods) do
					local line = mod[1]
					if type(line) == "string" and not mod[2] and (mod.level or 1) <= ilvl and mod.tradeHashes then
						local nl = normLine(line)
						for _, w in ipairs(wants) do
							if nl == w and baseWeight(mod, base.tags or {}) > 0 then
								local lo = rangeOf(line)
								if not alts[w] or (mod.level or 1) > alts[w].level then
									alts[w] = { hash = next(mod.tradeHashes), lo = lo, level = mod.level or 1 }
								end
							end
						end
					end
				end
				if best then best.alts = alts end
				t_insert(entry.stats, { text = p, any = GROUPS[key] ~= nil, best = best, nextT = nextT })
			end
			t_insert(out, entry)
		end
	end
	return out
end

local function fmtNum(n)
	if not n then return "?" end
	return (n == m_floor(n)) and tostring(m_floor(n)) or tostring(n)
end

-- ---------------------------------------------------------------- needs
-- What the character lacks right now (from PoB's calculation), and where to
-- fill it: which gear slot can roll it at this level, which guide passive
-- gives it, which gem to hold back. Slot targets are then ordered by this.
local NEED_MOD = {
	Fire = "#% to fire resistance", Cold = "#% to cold resistance", Lightning = "#% to lightning resistance",
	Chaos = "#% to chaos resistance", Spirit = "# to spirit", Life = "# to maximum life",
	Str = "# to strength", Dex = "# to dexterity", Int = "# to intelligence",
}
local NEED_KO = { Fire = "화염 저항", Cold = "냉기 저항", Lightning = "번개 저항", Chaos = "카오스 저항",
	Spirit = "정신력", Life = "생명력", Str = "힘", Dex = "민첩", Int = "지능" }
local NEED_WORD = { Fire = "fire resistance", Cold = "cold resistance", Lightning = "lightning resistance",
	Chaos = "chaos resistance", Spirit = "spirit", Life = "maximum life", Str = "strength", Dex = "dexterity", Int = "intelligence" }

function G.Needs(build)
	-- recomputed at most every 2 seconds (the result follows PoB's calc)
	local key = "G.Needs"
	G._memo = G._memo or {}
	local m = G._memo[key]
	local rev = tostring(build and build.outputRevision) .. "|" .. tostring(charLevel(build)) .. "|" .. tostring(G.stageManual)
	if m and m.rev == rev and os.clock() - m.t < 2 then return m.v end
	local v = G._NeedsRaw(build)
	G._memo[key] = { v = v, t = os.clock(), rev = rev }
	return v
end

function G._NeedsRaw(build)
	local out = build.calcsTab and build.calcsTab.mainOutput
	if not out then return {} end
	local lvl = charLevel(build)
	local needs = {}
	-- during the campaign aim for a level-appropriate resistance, the cap (75%)
	-- from the end of the campaign on
	local resGoal = lvl >= 60 and 75 or m_min(75, m_floor(lvl * 1.25))
	for _, e in ipairs({ "Fire", "Cold", "Lightning" }) do
		local cur = tonumber(out[e .. "Resist"]) or 0
		local miss = lvl >= 60 and (tonumber(out["Missing" .. e .. "Resist"]) or 0) or m_max(0, resGoal - cur)
		if miss > 0 then t_insert(needs, { key = e, amount = miss, text = s_format("%s %d%% 부족 (현재 %d%%, 레벨 %d 목표 %d%%)", NEED_KO[e], miss, cur, lvl, lvl >= 60 and 75 or resGoal) }) end
	end
	if lvl >= 40 and (tonumber(out.ChaosResist) or 0) < 0 then
		t_insert(needs, { key = "Chaos", amount = -out.ChaosResist, text = s_format("카오스 저항 %d%% (0 이상 권장)", out.ChaosResist) })
	end
	if (tonumber(out.SpiritUnreserved) or 0) < 0 then
		t_insert(needs, { key = "Spirit", amount = -out.SpiritUnreserved, text = s_format("정신력 %d 부족 (예약 스킬을 다 못 켜요)", -out.SpiritUnreserved) })
	end
	for _, a in ipairs({ "Str", "Dex", "Int" }) do
		local req, have = tonumber(out["Req" .. a]) or 0, tonumber(out[a]) or 0
		if req > have then t_insert(needs, { key = a, amount = req - have, text = s_format("%s %d 부족 (요구 %d, 현재 %d)", NEED_KO[a], req - have, req, have) }) end
	end
	local lifeBench = 40 + lvl * 11
	if (tonumber(out.Life) or 0) < lifeBench * 0.8 then
		t_insert(needs, { key = "Life", amount = lifeBench - (out.Life or 0), text = s_format("생명력 낮음 (%d, 이 레벨 기준 %d 정도 권장)", out.Life or 0, lifeBench) })
	end
	table.sort(needs, function(a, b) return (a.key == "Spirit" and 0 or 1) < (b.key == "Spirit" and 0 or 1) end)
	return needs
end

-- the item equipped in a slot and the value of a stat line on it
local function equippedItem(build, slotName)
	local it = build.itemsTab
	local slot = it and it.slots and it.slots[slotName]
	return slot and slot.selItemId and slot.selItemId ~= 0 and it.items[slot.selItemId] or nil
end

local function statOn(item, statText)
	if not item then return nil end
	local key = normLine(statText:gsub("^Pseudo%s+", ""))
	local wants = GROUPS[key] or { key }
	local total, found = 0, false
	for _, list in ipairs({ item.explicitModLines or {}, item.implicitModLines or {}, item.enchantModLines or {}, item.runeModLines or {} }) do
		for _, ml in ipairs(list) do
			local nl = normLine(ml.line or "")
			for _, w in ipairs(wants) do
				if nl == w then
					local v = tonumber((ml.line or ""):match("([%d%.]+)"))
					if v then
						found = true
						if GROUPS[key] then total = total + v else total = m_max(total, v) end
					end
				end
			end
		end
	end
	return found and total or nil
end

-- needs -> { need, slots = { {slot, base, lo, hi} }, node = guide step, gemHint }
function G.NeedPlan(build)
	-- recomputed at most every 2 seconds (the result follows PoB's calc)
	local key = "G.NeedPlan"
	G._memo = G._memo or {}
	local m = G._memo[key]
	local rev = tostring(build and build.outputRevision) .. "|" .. tostring(charLevel(build)) .. "|" .. tostring(G.stageManual)
	if m and m.rev == rev and os.clock() - m.t < 2 then return m.v end
	local v = G._NeedPlanRaw(build)
	G._memo[key] = { v = v, t = os.clock(), rev = rev }
	return v
end

function G._NeedPlanRaw(build)
	local stage = G.Stage(build)
	local data = build.data
	local mods = data and data.itemMods and data.itemMods.Item
	local lvl = charLevel(build)
	local plan = {}
	if not stage or not mods then return plan end
	local gear = G.GearAt(stage, lvl)
	local steps = G.Steps(build)
	for _, nd in ipairs(G.Needs(build)) do
		local entry = { need = nd, slots = {} }
		local want = NEED_MOD[nd.key]
		for _, g in ipairs(gear) do
			local base = data.itemBases[g.base]
			if base and not g.unique and not g.slot:find("Flask") and not g.slot:find("Charm") then
				local best
				for _, mod in pairs(mods) do
					if type(mod[1]) == "string" and not mod[2] and (mod.level or 1) <= lvl and normLine(mod[1]) == want and baseWeight(mod, base.tags or {}) > 0 then
						if not best or (mod.level or 1) > best.level then
							local lo, hi = rangeOf(mod[1])
							best = { level = mod.level or 1, lo = lo, hi = hi }
						end
					end
				end
				if best then t_insert(entry.slots, { slot = g.slot, base = g.base, lo = best.lo, hi = best.hi }) end
			end
		end
		table.sort(entry.slots, function(a, b) return (a.hi or 0) > (b.hi or 0) end)
		-- the next guide passive that gives it
		local word = NEED_WORD[nd.key]
		for _, st in ipairs(steps) do
			if not st.node.alloc then
				for _, line in ipairs(st.node.sd or {}) do
					if line:lower():find(word, 1, true) then entry.node = st break end
				end
				if entry.node then break end
			end
		end
		if nd.key == "Spirit" then
			entry.gemHint = "정신력 예약 스킬(지속 소환수 등)은 정신력이 생길 때까지 하나씩만 켜세요"
		end
		t_insert(plan, entry)
	end
	-- Split each shortfall over the slots: what the equipped item there
	-- already gives counts first, then each slot takes up to its best roll,
	-- spreading so one slot carries at most three of the needs (suffix slots).
	local load = {}
	G.slotNeeds = {}
	table.sort(plan, function(a, b) return a.need.amount > b.need.amount end)
	for _, e in ipairs(plan) do
		local remaining = e.need.amount
		local cands = {}
		for _, sl in ipairs(e.slots) do t_insert(cands, sl) end
		table.sort(cands, function(x, y)
			local lx, ly = load[x.slot] or 0, load[y.slot] or 0
			if lx ~= ly then return lx < ly end
			return (x.hi or 0) > (y.hi or 0)
		end)
		local pick = {}
		for _, sl in ipairs(cands) do
			if remaining <= 0 then break end
			if (load[sl.slot] or 0) < 3 then
				local have = statOn(equippedItem(build, sl.slot), NEED_MOD[e.need.key]) or 0
				local give = m_min(remaining, sl.hi or 0)
				-- an upgrade must beat what is already on that slot
				local target = m_min((have or 0) + give, sl.hi or 0)
				local gain = target - (have or 0)
				if gain > 0 then
					remaining = remaining - gain
					load[sl.slot] = (load[sl.slot] or 0) + 1
					t_insert(pick, { slot = sl.slot, base = sl.base, lo = sl.lo, hi = sl.hi, want = target, have = have or 0 })
					G.slotNeeds[sl.slot] = G.slotNeeds[sl.slot] or {}
					t_insert(G.slotNeeds[sl.slot], s_format("%s %s+", NEED_KO[e.need.key], fmtNum(math.ceil(target))))
				end
			end
		end
		e.allSlots = e.slots
		e.slots = pick
		e.left = remaining > 0 and remaining or 0
	end
	return plan
end

-- Per slot: how many of the target stats the equipped item reaches, what is
-- still missing, and the next goal (the next tier that unlocks).
function G.SlotStatus(build)
	-- recomputed at most every 2 seconds (the result follows PoB's calc)
	local key = "G.SlotStatus"
	G._memo = G._memo or {}
	local m = G._memo[key]
	local rev = tostring(build and build.outputRevision) .. "|" .. tostring(charLevel(build)) .. "|" .. tostring(G.stageManual)
	if m and m.rev == rev and os.clock() - m.t < 2 then return m.v end
	local v = G._SlotStatusRaw(build)
	G._memo[key] = { v = v, t = os.clock(), rev = rev }
	return v
end

function G._SlotStatusRaw(build)
	local stage = G.Stage(build)
	local lvl = charLevel(build)
	local out = {}
	if not stage then return out end
	for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
		local item = equippedItem(build, e.slot)
		local reached, total, missing, nextGoal, got = 0, 0, {}, nil, {}
		for _, st in ipairs(e.stats) do
			local name = T(st.text):gsub("%s*[%+%-]?#%%?", ""):gsub("^%s+", "")
			if st.best then
				total = total + 1
				local have = statOn(item, st.text)
				if have and have >= st.best.lo then
					reached = reached + 1
					t_insert(got, name)
				else
					t_insert(missing, s_format("%s %s 이상", name, fmtNum(st.best.lo)))
				end
			end
			if st.nextT and (not nextGoal or st.nextT.level < nextGoal.level) then
				nextGoal = { level = st.nextT.level, text = s_format("Lv%d부터 %s %s–%s", st.nextT.level, name, fmtNum(st.nextT.lo), fmtNum(st.nextT.hi)) }
			end
		end
		out[e.slot] = { slot = e.slot, item = item and (item.title or item.name) or nil, reached = reached, total = total, missing = missing, nextGoal = nextGoal, got = got }
	end
	return out
end

local function needLines(build, add, compact)
	local plan = G.NeedPlan(build)
	if #plan == 0 then
		add("^x33FF77지금 상태: 부족한 것 없음 ^8(저항·정신력·능력치·생명력 기준)")
		return
	end
	add("^xFF9050지금 상태에서 부족한 것 ^8— 이걸 먼저 메우는 쪽으로 템·노드·젬을 고르세요")
	for i, e in ipairs(plan) do
		if compact and i > 3 then break end
		local where = {}
		for _, sl in ipairs(e.slots) do
			t_insert(where, s_format("%s %s+%s", T(sl.slot), fmtNum(math.ceil(sl.want)), sl.have > 0 and s_format("(지금 %s)", fmtNum(sl.have)) or ""))
		end
		local extra = {}
		if #where > 0 then t_insert(extra, "템: " .. t_concat(where, ", ")) end
		if e.left and e.left > 0 then t_insert(extra, s_format("^xFF5050템으로 %s 더 모자람^8(다음 등급·패시브·레벨업으로)", fmtNum(math.ceil(e.left)))) end
		if e.node then t_insert(extra, s_format("패시브: %s번 %s", tostring(e.node.step or "전직"), T(e.node.node.dn))) end
		if e.gemHint then t_insert(extra, e.gemHint) end
		add(s_format("  ^xFF9050· ^7%s  ^8%s", e.need.text, t_concat(extra, " · ")))
	end
end
G.NeedLines = needLines

-- Item level a base needs so the target tiers can roll on it
local function neededIlvl(e)
	local n = 1
	for _, st in ipairs(e.stats) do if st.best then n = m_max(n, st.best.level) end end
	return n
end

local CATEGORY = {
	Belt = "accessory.belt", Amulet = "accessory.amulet", ["Ring 1"] = "accessory.ring", ["Ring 2"] = "accessory.ring",
	Helmet = "armour.helmet", ["Body Armour"] = "armour.chest", Gloves = "armour.gloves", Boots = "armour.boots",
}
local function tooHigh(e, lvl) return (e.baseLevel or 1) > lvl + 5 end

-- Trade query: guide base, the first three priorities at the target roll,
-- usable at the character's level
function G.TargetQuery(e, lvl)
	local plain, groups = {}, {}
	for i, st in ipairs(e.stats) do
		if i <= 3 and st.best and st.best.alts then
			if st.any then
				local g = {}
				for _, a in pairs(st.best.alts) do t_insert(g, { id = "explicit.stat_" .. a.hash, value = { min = a.lo } }) end
				if #g > 0 then t_insert(groups, { type = "count", value = { min = 1 }, filters = g }) end
			else
				for _, a in pairs(st.best.alts) do t_insert(plain, { id = "explicit.stat_" .. a.hash, value = { min = a.lo } }) end
			end
		end
	end
	local stats = {}
	if #plain > 0 then t_insert(stats, { type = "count", value = { min = m_max(1, #plain - (#groups > 0 and 1 or 0)) }, filters = plain }) end
	for _, g in ipairs(groups) do t_insert(stats, g) end
	if #stats == 0 then return nil end
	local q = { query = { status = { option = "online" }, type = e.base, stats = stats,
		filters = { type_filters = { filters = { rarity = { option = "nonunique" } } },
			req_filters = { filters = { lvl = { max = lvl } } } } },
		sort = { price = "asc" } }
	-- guide base not wearable yet: any base of that slot type
	if tooHigh(e, lvl) and CATEGORY[e.slot] then
		q.query.type = nil
		q.query.filters.type_filters.filters.category = { option = CATEGORY[e.slot] }
	end
	return q
end



local CUR_KO = { exalted = "엑잘티드 오브", chaos = "카오스 오브", divine = "신성한 오브", regal = "제왕의 오브",
	alch = "연금술의 오브", aug = "확장의 오브", transmute = "진화의 오브", wisdom = "감정 주문서", annul = "소멸의 오브", vaal = "바알 오브" }
local function curName(c) return CUR_KO[c] or T(tostring(c)) end
G.CurName = curName

-- cheap enough to just buy while levelling
local BUY_MAX = { exalted = 2, chaos = 0.5, regal = 3, alch = 3, aug = 10, transmute = 20, wisdom = 50 }

G.prices = {}
function G.PriceTargets(build)
	local A = _G.PoBKoreanAdvisor
	local league = A and A.currentLeague and A.currentLeague()
	local stage = G.Stage(build)
	if not A or not A.searchPrice then G.status = "시세 조회 기능을 못 찾았어요" return end
	if not league then
		-- fetch the character once to learn the league, then price
		if A.refresh then
			pcall(A.refresh)
			G.priceAfterLeague = os.time()
			G.status = "리그 확인하려고 캐릭터 불러오는 중... 끝나면 자동으로 시세를 찾아요"
		else
			G.status = "리그를 모르겠어요. '빌드 가져오기'에서 캐릭터를 한 번 고른 뒤 다시 누르세요"
		end
		return
	end
	local lvl = charLevel(build)
	G.priceTotal, G.priceDone = 0, 0
	G.priceStarted = os.time()
	for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
		local q = G.TargetQuery(e, lvl)
		if q then
			local key = e.slot
			G.prices[key] = { pending = true }
			G.priceTotal = G.priceTotal + 1
			A.searchPrice(q, league, function(res, err)
				G.prices[key] = { res = res, err = err, lvl = lvl }
				G.priceDone = G.priceDone + 1
				G.priceDirty = true
			end)
		end
	end
	G.status = ""
end

local ESSENCE = {
	["# to maximum life"] = "Essence of the Body", ["#% to fire resistance"] = "Essence of Insulation",
	["#% to cold resistance"] = "Essence of Thawing", ["#% to lightning resistance"] = "Essence of Grounding",
	["# to maximum mana"] = "Essence of the Mind",
}

-- buy / craft / farm for one slot
function G.Decision(e)
	local p = G.prices[e.slot]
	local need = neededIlvl(e)
	local craft = {}
	local ess
	for _, st in ipairs(e.stats) do
		local k = normLine(st.text:gsub("^Pseudo%s+", ""))
		if ESSENCE[k] then ess = ESSENCE[k] break end
		if GROUPS[k] then ess = ESSENCE["#% to fire resistance"] break end
	end
	local steps = s_format("흰 %s (아이템 레벨 %d 이상) → %s → %s → %s → %s", T(e.base), need,
		T("Orb of Transmutation"), T("Orb of Augmentation"), T("Regal Orb"), T("Exalted Orb"))
	if ess then steps = steps .. s_format("  ^8(첫 옵션 고정: %s)", T("Lesser " .. ess)) end
	if not p then return nil, steps, need end
	if p.pending then return "^x8888FF시세 확인 중...", steps, need end
	if p.err then return "^8" .. p.err, steps, need end
	local r = p.res
	if not r or (r.count or 0) == 0 then
		return "^x70C0FF시장에 없어요 → 이 수치 나올 때까지 파밍하거나 직접 만드세요", steps, need
	end
	local max = BUY_MAX[r.currency]
	if max and r.amount <= max then
		return s_format("^x33FF77지금 사세요 ^7%s %s ^8(최저 %s, 매물 %d개)", tostring(r.amount), curName(r.currency), tostring(r.min), r.count), steps, need
	end
	return s_format("^xFFD700비싸요 ^7%s %s ^8(매물 %d개) → 직접 만들거나 파밍하세요", tostring(r.amount), curName(r.currency), r.count), steps, need
end

-- ---------------------------------------------------------------- item filter
-- Builds a levelling filter from the guide (uniques, bases with the item
-- level they need, uncut gems, crafting currency) and checks any filter
-- (pasted or a *.filter file) for items the guide needs that it would hide.

local CLASS = {
	["Helmet"] = "Helmets", ["Body Armour"] = "Body Armours", ["Gloves"] = "Gloves", ["Boots"] = "Boots",
	["Ring"] = "Rings", ["Amulet"] = "Amulets", ["Belt"] = "Belts", ["Shield"] = "Shields",
	["Sceptre"] = "Sceptres", ["Staff"] = "Staves", ["Wand"] = "Wands", ["Focus"] = "Foci",
	["One Handed Mace"] = "One Hand Maces", ["Two Handed Mace"] = "Two Hand Maces", ["Quarterstaff"] = "Quarterstaves",
	["Flask"] = "Flasks", ["Charm"] = "Charms", ["Buckler"] = "Bucklers", ["Talisman"] = "Talismans",
}
local CURRENCY = { "Orb of Transmutation", "Orb of Augmentation", "Regal Orb", "Exalted Orb", "Chaos Orb",
	"Divine Orb", "Orb of Alchemy", "Vaal Orb", "Gemcutter's Prism", "Glassblower's Bauble", "Artificer's Orb" }
local GEMS = { "Uncut Skill Gem", "Uncut Support Gem", "Uncut Spirit Gem" }

local function baseInfo(build, name)
	local b = build.data.itemBases and build.data.itemBases[name]
	if not b then return nil end
	local cls = CLASS[b.type] or (b.type and b.type:find("Flask") and "Flasks") or b.type
	if b.type == "Flask" and b.subType then cls = b.subType .. " Flasks" end
	return b, cls
end

-- Items the guide needs right now: { name, class, base, rarity, ilvl, why, level = "critical"|"useful" }
function G.CriticalItems(build)
	local out = {}
	local stage = G.Stage(build)
	if not stage then return out end
	local lvl = charLevel(build)
	for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
		local _, cls = baseInfo(build, e.base)
		t_insert(out, { name = e.base .. " (레어)", class = cls, base = e.base, rarity = "Rare", ilvl = lvl, why = T(e.slot) .. " 업그레이드", level = "critical" })
		if not tooHigh(e, lvl) then
			t_insert(out, { name = e.base .. " (흰색)", class = cls, base = e.base, rarity = "Normal", ilvl = m_max(lvl, neededIlvl(e)), why = T(e.slot) .. " 제작 베이스", level = "useful" })
		end
	end
	for _, g in ipairs(G.GearAt(stage, lvl)) do
		if g.unique then
			local _, cls = baseInfo(build, g.base)
			t_insert(out, { name = g.unique, class = cls, base = g.base, rarity = "Unique", ilvl = lvl, why = "가이드 고유템", level = "critical" })
		elseif g.slot:find("Flask") or g.slot:find("Charm") then
			local _, cls = baseInfo(build, g.base)
			t_insert(out, { name = g.base, class = cls, base = g.base, rarity = "Normal", ilvl = lvl, why = T(g.slot), level = "useful" })
		end
	end
	for _, gname in ipairs(GEMS) do
		t_insert(out, { name = gname, class = gname:gsub("Gem$", "Gems"), base = gname, rarity = "Normal", ilvl = lvl, why = "가이드 스킬·보조 젬", level = "critical" })
	end
	for i, c in ipairs(CURRENCY) do
		t_insert(out, { name = c, class = "Stackable Currency", base = c, rarity = "Normal", ilvl = lvl, why = "제작 재료", level = i <= 4 and "critical" or "useful" })
	end
	return out
end

local function q(s) return '"' .. s .. '"' end

function G.BuildFilter(build) return G.WithAutoStage(G._BuildFilterAuto, build) end

function G._BuildFilterAuto(build)
	local stage = G.Stage(build)
	if not stage then return nil end
	local lvl = charLevel(build)
	local L = {}
	local function add(s) t_insert(L, s) end
	-- reference table shown in PoB: { label, colour, names }
	local sections = {}
	G.filterSections = sections
	local function sec(label, col, list)
		local names, seenN = {}, {}
		for _, n in ipairs(list or {}) do
			local k = T((n:gsub('^"', ""):gsub('"$', "")))
			if not seenN[k] then seenN[k] = true t_insert(names, k) end
		end
		t_insert(sections, { label = label, col = col, names = names })
	end
	add(s_format("# PoB 한국어판 가이드 필터 — %s / %s / Lv%d / %s", G.group.name, stage.label, lvl, os.date("%Y-%m-%d %H:%M")))
	add("# 가이드 기준으로 PoB가 만든 레벨링 필터. 레벨업·단계가 바뀌면 PoB에서 다시 만들어 붙여넣으세요.")
	add("# 흰색 장비는 가이드 베이스만, 못 쓰는 무기는 숨겨요.")
	add("# 색 구분 (내 캐릭터용 3단계)")
	add("#   밝은 초록 = 지금 필요 (가이드 현재 단계)")
	add("#   청록      = 중간 지점 (AI 코치가 가이드까지 가는 길에 쓰라는 템)")
	add("#   보라      = 미래 빌드 (가이드 다음 단계·후반 고유템과 베이스 — 주워서 보관)")
	add("# 팔 템: 빨강 S > 금색 A > 노랑 B / 파랑 = 제작 베이스·재료")
	add("")
	sec("가치 S · 최고가 화폐 (빨간 배경, 큰 소리)", "^xFF3030", { "Divine Orb", "Mirror of Kalandra", "Perfect Exalted Orb", "Perfect Chaos Orb", "Fracturing Orb" })
	add("# [가치 S] 최고가 화폐 — 빨간 배경, 큰 소리")
	add('Show\n\tBaseType == "Mirror of Kalandra" "Divine Orb" "Perfect Exalted Orb" "Perfect Chaos Orb" "Perfect Regal Orb" "Hinekora\'s Lock" "Fracturing Orb"')
	add("\tSetFontSize 45\n\tSetTextColor 255 255 255\n\tSetBorderColor 255 0 0\n\tSetBackgroundColor 200 0 0\n\tPlayAlertSound 6 300\n\tPlayEffect Red\n\tMinimapIcon 0 Red Star")
	add("")
	sec("가치 A · 팔아도 좋은 화폐 (금색)", "^xFFD700", { "Exalted Orb", "Chaos Orb", "Orb of Annulment", "Vaal Orb", "Orb of Chance" })
	add("# [가치 A] 팔아도 좋은 화폐·재료")
	add('Show\n\tBaseType == "Exalted Orb" "Chaos Orb" "Orb of Annulment" "Vaal Orb" "Greater Exalted Orb" "Greater Chaos Orb" "Greater Regal Orb" "Orb of Chance"')
	add("\tSetFontSize 43\n\tSetTextColor 255 215 0\n\tSetBorderColor 255 215 0\n\tSetBackgroundColor 60 45 0\n\tPlayAlertSound 2 250\n\tPlayEffect Yellow\n\tMinimapIcon 1 Yellow Star")
	add("")
	sec("가치 B · 아이템 레벨 75+ 반지·목걸이·허리띠, 경로석·서판·주얼 (노랑)", "^xE6C83C", {})
	add("# [가치 B] 제작 재료로 팔리는 높은 아이템 레벨 장신구 (레어/흰색)")
	add('Show\n\tClass == "Rings" "Amulets" "Belts"\n\tRarity Normal Rare\n\tItemLevel >= 75')
	add("\tSetFontSize 40\n\tSetBorderColor 230 200 60\n\tMinimapIcon 2 Yellow Diamond")
	add("")
	add("# [가치 B] 경로석·서판·주얼 — 엔드게임 재료")
	add('Show\n\tClass "Waystone" "Tablet" "Jewel" "Relic"\n\tSetFontSize 40\n\tSetBorderColor 230 200 60\n\tMinimapIcon 2 Yellow Square')
	add("")
	local uniques, rares = {}, {}
	for _, g in ipairs(G.GearAt(stage, lvl)) do if g.unique then t_insert(uniques, q(g.base)) end end
	if #uniques > 0 then
		local un = {}
		for _, g in ipairs(G.GearAt(stage, lvl)) do if g.unique then t_insert(un, g.unique) end end
		sec("지금 필요 · 가이드 현재 단계 고유템 (초록 테두리)", "^x33FF77", un)
		add("# [지금 필요] 가이드 현재 단계 고유템")
		add("Show")
		add("\tRarity Unique")
		add("\tBaseType == " .. t_concat(uniques, " "))
		add("\tSetFontSize 45\n\tSetTextColor 175 96 37\n\tSetBorderColor 51 255 119\n\tSetBackgroundColor 0 50 20\n\tPlayAlertSound 3 300\n\tPlayEffect Green\n\tMinimapIcon 0 Green Star")
		add("")
	end
	-- AI coach: items it told you to buy or collect
	local C = _G.PoBKoreanCoach
	local plan = C and C.plan
	if plan then
		local aiBases, aiUniques = {}, {}
		local function consider(name)
			if type(name) ~= "string" then return end
			name = name:gsub("^%s+", ""):gsub("%s+$", "")
			if build.data.itemBases[name] then t_insert(aiBases, q(name)) return end
			for fullName, item in pairs(main.uniqueDB and main.uniqueDB.list or {}) do
				if (item.title or "") == name then t_insert(aiUniques, q(item.baseName)) return end
			end
			for _, c in ipairs(CURRENCY) do if c == name then t_insert(aiBases, q(name)) return end end
		end
		for _, b in ipairs(plan.buy or {}) do consider(type(b) == "table" and b.item or b) end
		for _, c in ipairs(plan.collect or {}) do consider(c) end
		if #aiUniques > 0 then
			sec("중간 지점 · AI 코치가 고른 고유템 (청록)", "^x00C8A0", aiUniques)
			add("# [중간 지점] AI 코치가 고른 고유템 (" .. tostring(C.updated or "") .. ")")
			add("Show\n\tRarity Unique\n\tBaseType == " .. t_concat(aiUniques, " ") .. "\n\tSetFontSize 44\n\tSetTextColor 175 96 37\n\tSetBorderColor 0 200 160\n\tSetBackgroundColor 0 40 35\n\tPlayAlertSound 3 250\n\tMinimapIcon 0 Cyan Star")
			add("")
		end
		if #aiBases > 0 then
			sec("중간 지점 · AI 코치가 쓰거나 모으라고 한 템 (청록)", "^x00C8A0", aiBases)
			add("# [중간 지점] AI 코치가 쓰거나 모으라고 한 템")
			add("Show\n\tBaseType == " .. t_concat(aiBases, " ") .. "\n\tRarity Magic Rare Unique\n\tSetFontSize 42\n\tSetBorderColor 0 200 160\n\tMinimapIcon 1 Cyan Circle")
			add("")
		end
	end
	-- [지금 필요] rares of the current stage's bases come before the future ones
	do
		local seenR = {}
		for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
			if not seenR[e.base] then seenR[e.base] = true t_insert(rares, q(e.base)) end
		end
	end
	if #rares > 0 then
		sec("지금 필요 · 가이드 베이스 레어, 업그레이드 후보 (초록 테두리)", "^x33FF77", rares)
		local cb = {}
		local seenB = {}
		for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
			if not seenB[e.base] then seenB[e.base] = true t_insert(cb, s_format("%s ilvl %d+", T(e.base), neededIlvl(e))) end
		end
		sec("제작 베이스 · 흰색·파란색 (파랑 테두리)", "^x70C0FF", cb)
		add("# [지금 필요] 가이드 현재 단계 베이스 레어 (업그레이드 후보)")
		add("Show\n\tRarity Rare\n\tBaseType == " .. t_concat(rares, " ") .. "\n\tSetFontSize 44\n\tSetBorderColor 51 255 119\n\tPlayAlertSound 1 200\n\tMinimapIcon 1 Green Diamond")
		add("")
	end
	-- future stages of the guide
	local futU, futB, seenF = {}, {}, {}
	for _, fs in ipairs(G.group.stages) do
		if fs.startLevel > stage.startLevel then
			for _, gi in ipairs(G.GearAt(fs, fs.startLevel)) do
				if gi.base ~= "" and not seenF[gi.base .. tostring(gi.unique)] then
					seenF[gi.base .. tostring(gi.unique)] = true
					if gi.unique then t_insert(futU, q(gi.base)) elseif build.data.itemBases[gi.base] then t_insert(futB, q(gi.base)) end
				end
			end
		end
	end
	if #futU > 0 then
		sec("미래 빌드 · 다음 단계 고유템, 주워서 보관 (보라)", "^xB478FF", futU)
		add("# [미래 빌드] 가이드 다음 단계 고유템 — 주워서 보관")
		add("Show\n\tRarity Unique\n\tBaseType == " .. t_concat(futU, " ") .. "\n\tSetFontSize 44\n\tSetTextColor 175 96 37\n\tSetBorderColor 180 120 255\n\tSetBackgroundColor 35 15 50\n\tPlayAlertSound 3 250\n\tMinimapIcon 0 Purple Star")
		add("")
	end
	if #futB > 0 then
		sec("미래 빌드 · 다음 단계 베이스 레어 (보라)", "^xB478FF", futB)
		add("# [미래 빌드] 다음 단계 베이스 (레어·높은 아이템 레벨 흰색)")
		add("Show\n\tBaseType == " .. t_concat(futB, " ") .. "\n\tRarity Rare\n\tSetFontSize 40\n\tSetBorderColor 180 120 255\n\tMinimapIcon 2 Purple Diamond")
		add("")
	end
	sec("그 외 고유템 · 시세 확인해서 파세요 (주황 글자, 노랑 테두리)", "^xAF6025", {})
	add("# 그 외 고유템 — 시세 확인해서 파세요")
	add("Show\n\tRarity Unique\n\tSetFontSize 42\n\tSetTextColor 175 96 37\n\tSetBorderColor 230 200 60\n\tMinimapIcon 1 Orange Pentagon")
	add("")
	sec("제작 화폐 (금색 테두리)", "^xFFD700", CURRENCY)
	add("# 제작 화폐")
	add("Show")
	add("\tClass == \"Stackable Currency\"")
	local cur = {}
	for _, c in ipairs(CURRENCY) do t_insert(cur, q(c)) end
	add("\tBaseType == " .. t_concat(cur, " "))
	add("\tSetFontSize 42\n\tSetBorderColor 255 215 0\n\tPlayAlertSound 2 200\n\tMinimapIcon 1 Yellow Circle")
	add("")
	add("# 에센스")
	add("Show\n\tBaseType \"Essence\"\n\tSetFontSize 40\n\tSetBorderColor 120 200 255\n\tMinimapIcon 2 Blue Circle")
	add("")
	sec("스킬·보조·정신 젬 (청록 테두리)", "^x1EC8C8", GEMS)
	add("# 스킬·보조·정신 젬 (가이드 젬)")
	local gems = {}
	for _, g in ipairs(GEMS) do t_insert(gems, q(g)) end
	add("Show\n\tBaseType == " .. t_concat(gems, " ") .. "\n\tSetFontSize 42\n\tSetBorderColor 30 200 200\n\tPlayAlertSound 6 200\n\tMinimapIcon 1 Cyan Triangle")
	add("")
	local seenC = {}
	for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
		if seenC[e.base] or tooHigh(e, lvl) then goto nextCraft end
		seenC[e.base] = true
		add(s_format("# %s 제작 베이스 (아이템 레벨 %d 이상)", T(e.slot), neededIlvl(e)))
		add(s_format("Show\n\tBaseType == %s\n\tRarity Normal Magic\n\tItemLevel >= %d\n\tSetFontSize 38\n\tSetBorderColor 112 192 255", q(e.base), neededIlvl(e)))
		add("")
		::nextCraft::
	end
	-- hide what this character does not need: white gear that is not a guide
	-- base, and normal/magic weapons of classes it cannot use
	local USE = {
		Sorceress = { "Wand", "Stave", "Sceptre", "Foci", "Shield" }, Witch = { "Wand", "Stave", "Sceptre", "Foci", "Shield" },
		Druid = { "Talisman", "Stave", "Sceptre", "Foci", "Shield" }, Warrior = { "Mace", "Shield", "Sceptre" },
		Mercenary = { "Crossbow", "Shield", "Buckler" }, Ranger = { "Bow", "Quiver", "Spear", "Buckler" },
		Huntress = { "Spear", "Buckler", "Bow", "Quiver" }, Monk = { "Quarterstaves", "Buckler" },
	}
	local WEAPONS = { "Mace", "Axe", "Sword", "Bow", "Crossbow", "Spear", "Claw", "Dagger", "Flail", "Quarterstaves", "Talisman", "Wand", "Stave", "Sceptre", "Foci", "Buckler", "Quiver" }
	local cls = build.spec and build.spec.curClassName
	local can = USE[cls or ""]
	if can then
		local hide = {}
		for _, w in ipairs(WEAPONS) do
			local ok = false
			for _, c in ipairs(can) do if c == w or (w == "Bow" and c == "Crossbow") then ok = ok or c == w end end
			if not ok then t_insert(hide, q(w)) end
		end
		-- "Bow" would also catch "Crossbows"; keep it only when both are unusable
		if #hide > 0 then
			add(s_format("# 숨김: %s가 못 쓰는 무기 (흰색·파란색)", T(cls)))
			add("Hide\n\tRarity Normal Magic\n\tClass " .. t_concat(hide, " "))
			add("")
		end
	end
	add("# 숨김: 가이드 베이스가 아닌 흰색 장비")
	add('Hide\n\tRarity Normal\n\tClass "Body Armour" "Helmet" "Glove" "Boot" "Shield" "Belt" "Ring" "Amulet" "Buckler" "Foci" "Quiver"')
	add("")
	add("# 나머지 — 보이게 (파란색·노란색 등)")
	add("Show")
	-- drop names the game does not know (the website rejects the whole filter)
	local K = _G.PoBKorean
	local dropped = {}
	local function known(n)
		if build.data.itemBases[n] then return true end
		return K and K.translate and K.translate(n) ~= n
	end
	local out = {}
	for _, line in ipairs(L) do
		local lead = line:match("^(\tBaseType == )")
		if lead then
			local keep = {}
			for n in line:gmatch('"([^"]+)"') do
				if known(n) then t_insert(keep, q(n)) else t_insert(dropped, n) end
			end
			-- dedupe
			local seenK, uniq = {}, {}
			for _, k in ipairs(keep) do if not seenK[k] then seenK[k] = true t_insert(uniq, k) end end
			line = #uniq > 0 and (lead .. t_concat(uniq, " ")) or "\tBaseType == \"__none__\""
		end
		for sub in (line .. "\n"):gmatch("([^\n]*)\n") do t_insert(out, sub) end
	end
	-- blocks whose BaseType list became empty are removed
	local final, i = {}, 1
	while i <= #out do
		if out[i] == "Show" and out[i + 1] and out[i + 1]:find("__none__", 1, true) then
			i = i + 1
			while out[i] and out[i] ~= "" do i = i + 1 end
		else
			t_insert(final, out[i])
			i = i + 1
		end
	end
	G.filterDropped = dropped
	return t_concat(final, "\n") .. "\n"
end

G.autoFilter = true
function G.SaveFilter(build, silent)
	local text = G.BuildFilter(build)
	if not text then return nil end
	G.filterMade = true
	local pathOut = (home and (home .. "/Downloads/") or ((userDir or ".") .. "/")) .. "PoB_가이드_필터.filter"
	local f = io.open(pathOut, "wb")
	if f then f:write(text) f:close() end
	if not silent and type(Copy) == "function" then pcall(Copy, text) end
	G.status = silent and ("필터 자동 갱신됨 " .. os.date("%H:%M") .. " — 웹 필터에 다시 붙여넣으면 엑박에 반영돼요")
		or "필터를 만들었어요: 다운로드/PoB_가이드_필터.filter (클립보드에도 복사됨)"
	if userDir then
		local m = io.open(userDir .. "/ko_filter_on.txt", "w")
		if m then m:write("1") m:close() end
	end
	return pathOut
end

-- Minimal filter engine: Show/Hide blocks, BaseType / Class / Rarity /
-- ItemLevel / AreaLevel / DropLevel conditions, Continue.
local RARITY = { Normal = 1, Magic = 2, Rare = 3, Unique = 4 }

local function parseFilter(text)
	local blocks, cur = {}, nil
	local n = 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		n = n + 1
		local l = line:gsub("#.*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
		local kw = l:match("^(%a+)")
		if kw == "Show" or kw == "Hide" or kw == "Minimal" then
			cur = { action = kw, line = n, conds = {}, cont = false }
			t_insert(blocks, cur)
		elseif cur and kw then
			if kw == "Continue" then cur.cont = true
			elseif kw == "BaseType" or kw == "Class" or kw == "Rarity" or kw == "ItemLevel" or kw == "AreaLevel" or kw == "DropLevel" then
				local rest = l:sub(#kw + 1):gsub("^%s+", "")
				local op = rest:match("^([<>=!]+)") or ""
				rest = rest:sub(#op + 1)
				local vals = {}
				for qv in rest:gmatch('"([^"]*)"') do t_insert(vals, qv) end
				if #vals == 0 then for w in rest:gmatch("(%S+)") do t_insert(vals, w) end end
				t_insert(cur.conds, { kw = kw, op = op, vals = vals })
			elseif not kw:match("^Set") and not kw:match("^Play") and kw ~= "MinimapIcon" and kw ~= "DisableDropSound" and kw ~= "EnableDropSound" and kw ~= "CustomAlertSound" then
				cur.unknown = true
			end
		end
	end
	return blocks
end

local function numCmp(op, a, b)
	if op == ">=" then return a >= b elseif op == ">" then return a > b elseif op == "<=" then return a <= b
	elseif op == "<" then return a < b elseif op == "!=" or op == "!" then return a ~= b end
	return a == b
end

local function condMatch(c, it, areaLevel)
	if c.kw == "BaseType" or c.kw == "Class" then
		local v = (c.kw == "BaseType") and it.base or it.class
		if not v then return nil end
		local hit = false
		for _, x in ipairs(c.vals) do
			if c.op == "==" then hit = hit or (v == x) else hit = hit or (v:find(x, 1, true) ~= nil) end
		end
		if c.op == "!=" or c.op == "!" then return not hit end
		return hit
	elseif c.kw == "Rarity" then
		local r = RARITY[it.rarity]
		local hit = false
		for _, x in ipairs(c.vals) do
			if RARITY[x] then
				if c.op == "" or c.op == "==" or c.op == "=" then hit = hit or r == RARITY[x] else hit = hit or numCmp(c.op, r, RARITY[x]) end
			end
		end
		return hit
	elseif c.kw == "ItemLevel" or c.kw == "AreaLevel" then
		local v = c.kw == "ItemLevel" and it.ilvl or areaLevel
		local x = tonumber(c.vals[1])
		if not x then return nil end
		return numCmp(c.op, v, x)
	end
	return nil
end

-- -> list of { item, action, line, sure }
function G.CheckFilter(build, text)
	local blocks = parseFilter(text)
	local areaLevel = charLevel(build)
	local res = {}
	for _, it in ipairs(G.CriticalItems(build)) do
		local verdict
		for _, b in ipairs(blocks) do
			local ok, unsure = true, b.unknown
			for _, c in ipairs(b.conds) do
				local m = condMatch(c, it, areaLevel)
				if m == false then ok = false break end
				if m == nil then unsure = true end
			end
			if ok and not b.cont then verdict = { action = b.action, line = b.line, sure = not unsure } break end
		end
		t_insert(res, { item = it, action = verdict and verdict.action or "Show", line = verdict and verdict.line, sure = verdict == nil or verdict.sure })
	end
	return res, #blocks
end

local function newestFilterFile()
	if not home then return nil end
	local best, own
	for _, f in ipairs(listFiles(home .. "/Downloads/*.filter")) do
		if f.name:find("PoB_", 1, true) then own = f
		elseif not best or (f.mod or 0) > (best.mod or 0) then best = f end
	end
	-- another filter if there is one (e.g. downloaded from the web), else PoB's own
	best = best or own
	return best and (home .. "/Downloads/" .. best.name)
end

function G.OpenFilterPopup(text, source)
	local mk = getMake()
	local build = currentBuild()
	local controls = {}
	local y = 18
	local function addLine(sx) t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, sx)) y = y + 18 end
	addLine("^xFFD700아이템 필터 ^8— 가이드 단계와 레벨에 맞춰 만들고, 쓰는 필터가 중요한 템을 숨기는지 검사해요")
	addLine("^8엑스박스: pathofexile.com > 아이템 필터에서 내 필터에 붙여넣고 저장 → 엑박에서 그 필터를 구독하면 자동으로 따라와요")
	addLine("^8한 번 만들면 레벨업·단계 변경·AI 코칭 때마다 다운로드 폴더의 필터 파일이 자동으로 갱신돼요")
	if G.status ~= "" then addLine("^x33FF77" .. G.status) end
	y = y + 6
	-- reference table of the guide filter
	if build and not G.filterSections then pcall(G.BuildFilter, build) end
	if G.filterSections then
		addLine("^xFFD700필터 참조표 ^8(가이드 필터의 색과 들어 있는 템)")
		for _, sc in ipairs(G.filterSections) do
			if y > 470 then break end
			local names = t_concat(sc.names, ", ")
			if #names > 110 then names = names:sub(1, 107):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "") .. "…" end
			addLine(s_format("%s■ %s", sc.col, sc.label))
			if names ~= "" then
				t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 40, y - 2, 0, 14 }, "^7" .. names))
				y = y + 16
			end
		end
		y = y + 6
	end
	if text then
		local res, nBlocks = G.CheckFilter(build, text)
		local bad, maybe = {}, {}
		for _, r in ipairs(res) do
			if r.action == "Hide" then
				if r.sure then t_insert(bad, r) else t_insert(maybe, r) end
			end
		end
		addLine(s_format("^7검사한 필터: ^8%s (%d개 규칙)", source or "붙여넣은 필터", nBlocks))
		if #bad == 0 and #maybe == 0 then
			addLine("^x33FF77가이드에 필요한 템을 숨기지 않아요")
		end
		for _, r in ipairs(bad) do
			if y > 560 then break end
			addLine(s_format("%s숨김! ^7%s ^8(%s) — %d번째 줄", r.item.level == "critical" and "^xFF5050큰일나요 " or "^xFF9050주의 ", T(r.item.name), r.item.why, r.line or 0))
		end
		for _, r in ipairs(maybe) do
			if y > 560 then break end
			addLine(s_format("^xFFD700숨길 수도 ^7%s ^8(%s) — %d번째 줄 조건 확인", T(r.item.name), r.item.why, r.line or 0))
		end
	else
		addLine("^8검사할 필터가 없어요. 아래에서 고르세요.")
	end
	y = y + 14
	controls.make = mk("ButtonControl", nil, { -300, y, 180, 22 }, "가이드 필터 만들기·복사", function()
		G.SaveFilter(build)
		main:ClosePopup()
		G.OpenFilterPopup(G.BuildFilter(build), "방금 만든 가이드 필터")
	end)
	controls.paste = mk("ButtonControl", nil, { -100, y, 200, 22 }, "복사한 필터 검사", function()
		local t = type(Paste) == "function" and Paste() or nil
		main:ClosePopup()
		G.OpenFilterPopup(t and t ~= "" and t or nil, "클립보드")
	end)
	controls.file = mk("ButtonControl", nil, { 120, y, 200, 22 }, "다운로드 .filter 검사", function()
		local p = newestFilterFile()
		local f = p and io.open(p, "rb")
		local t = f and f:read("*a")
		if f then f:close() end
		main:ClosePopup()
		G.OpenFilterPopup(t, p and p:match("([^/]+)$") or "없음")
	end)
	y = y + 30
	controls.close = mk("ButtonControl", nil, { 0, y, 100, 20 }, "닫기", function() main:ClosePopup() end)
	main:OpenPopup(900, y + 32, "아이템 필터", controls, nil, nil, "close")
end

-- ---------------------------------------------------------------- tree badges

local function hookTree()
	if G.treeHooked or type(common) ~= "table" or not common.classes then return end
	local cls = common.classes.PassiveTreeView
	if not cls or not rawget(cls, "Draw") then return end
	G.treeHooked = true
	local orig = cls.Draw
	cls.Draw = function(self, build, viewPort, inputEvents, ...)
		local res = { orig(self, build, viewPort, inputEvents, ...) }
		if G.showOnTree and G.group and build and build.spec and build.spec.tree then
			local ok, err = pcall(function()
				local steps = G.WithAutoStage(G.Steps, build)
				if #steps == 0 then return end
				local tree = build.spec.tree
				local scale = m_min(viewPort.width, viewPort.height) / tree.size * self.zoom
				local offX = self.zoomX + viewPort.x + viewPort.width / 2
				local offY = self.zoomY + viewPort.y + viewPort.height / 2
				local function badge(node, label, r_, g_, b_, col)
					if not node.x or not node.y then return end
					local x, y = node.x * scale + offX, node.y * scale + offY
					if x < viewPort.x or x > viewPort.x + viewPort.width or y < viewPort.y or y > viewPort.y + viewPort.height then return end
					local r = m_max(9, 50 * scale / self.zoom ^ 0.2)
					SetDrawColor(r_, g_, b_, 0.95)
					DrawImage(nil, x - r, y - r, r * 2, 3)
					DrawImage(nil, x - r, y + r - 3, r * 2, 3)
					DrawImage(nil, x - r, y - r, 3, r * 2)
					DrawImage(nil, x + r - 3, y - r, 3, r * 2)
					if label then
						local w = DrawStringWidth(16, "VAR BOLD", label) + 8
						SetDrawColor(0, 0, 0, 0.85)
						DrawImage(nil, x + r - 4, y - r - 6, w, 18)
						DrawString(x + r, y - r - 5, "LEFT", 16, "VAR BOLD", col .. label)
					end
				end
				SetDrawLayer(nil, 96)
				local shownNext = 0
				for _, s in ipairs(steps) do
					if not s.node.alloc then
						if s.now then
							badge(s.node, s.asc and "전직" or (tostring(s.step) .. (s.attr and (" " .. s.attr) or "")), 0.2, 1, 0.45, "^x33FF77")
						elseif shownNext < 8 then
							shownNext = shownNext + 1
							badge(s.node, tostring(s.step) .. (s.attr and (" " .. s.attr) or ""), 0.6, 0.6, 0.6, "^xAAAAAA")
						end
					end
				end
				for _, node in ipairs(G.WithAutoStage(G.OffGuide, build)) do badge(node, "X", 1, 0.25, 0.25, "^xFF5050") end
				SetDrawColor(1, 1, 1)
			end)
			if not ok then G.status = "트리 표시 오류: " .. tostring(err) end
		end
		return unpack(res)
	end
end

-- ---------------------------------------------------------------- PoB sets

-- Add a socket group without PoB's text paste (which keeps ASCII only and
-- cannot parse names with commas such as "Kelari, the Tainted Sands").
local function addGroup(st, label, gems)
	local g = { label = label, enabled = true, gemList = {} }
	for _, gem in ipairs(gems) do
		t_insert(g.gemList, { nameSpec = gem[1], level = gem[2] or 20, quality = 0, enabled = true, count = 1,
			corrupted = false, corruptLevel = 0, enableGlobal1 = true, enableGlobal2 = true })
	end
	if #g.gemList == 0 then return end
	t_insert(st.socketGroupList, g)
	if st.ProcessSocketGroup then pcall(st.ProcessSocketGroup, st, g) end
	st.build.buildFlag = true
end

local function isGuide(title) return type(title) == "string" and title:sub(1, #PREFIX) == PREFIX end

local function gemLevel(lvl) return m_max(1, m_min(20, m_floor(lvl * 0.28) + 1)) end

function G.MakeSets(build)
	local stage = G.Stage(build)
	if not build or not stage then return end
	local lvl = charLevel(build)
	local steps = G.Steps(build)
	-- tree: guide nodes up to the available points (whole stage at 100)
	local tt = build.treeTab
	for i = #tt.specList, 1, -1 do
		if isGuide(tt.specList[i].title) and i ~= tt.activeSpec then
			table.remove(tt.specList, i)
			if tt.activeSpec > i then tt.activeSpec = tt.activeSpec - 1 end
		end
	end
	local cur = build.spec
	local spec = getMake()("PassiveSpec", build, cur.treeVersion)
	local hashes = {}
	for _, s in ipairs(steps) do if s.now then t_insert(hashes, s.node.id) end end
	spec:ImportFromNodeList(stage.ascendancy, nil, nil, 0, hashes, {}, {}, {})
	spec.title = s_format("%s %s · Lv%d", PREFIX, stageName(stage.label), lvl)
	t_insert(tt.specList, spec)
	G.specIdx = #tt.specList
	-- skills at this level
	local st = build.skillsTab
	for i = #st.skillSetOrderList, 1, -1 do
		local id = st.skillSetOrderList[i]
		if id ~= st.activeSkillSetId and st.skillSets[id] and isGuide(st.skillSets[id].title) then st:DeleteSkillSet(id, i) end
	end
	local origId = st.activeSkillSetId
	local set = st:NewSkillSet(nil, s_format("%s %s · Lv%d", PREFIX, stageName(stage.label), lvl))
	st:SetActiveSkillSet(set.id)
	local gl = gemLevel(lvl)
	for _, sk in ipairs(G.SkillsAt(build, stage, lvl)) do
		local gems = { { sk.name, gl } }
		for _, sup in ipairs(sk.supports) do t_insert(gems, { sup.name, 1 }) end
		addGroup(st, "", gems)
	end
	st:SetActiveSkillSet(origId)
	G.skillSetId = set.id
	-- gear: uniques as named, other slots as the guide's base type
	local it = build.itemsTab
	for i = #it.itemSetOrderList, 1, -1 do
		local id = it.itemSetOrderList[i]
		if id ~= it.activeItemSetId and it.itemSets[id] and isGuide(it.itemSets[id].title) then it:DeleteItemSet(id, i) end
	end
	local iset = it:CopyItemSet(it.activeItemSetId, s_format("%s %s 장비", PREFIX, stageName(stage.label)))
	local db = main.uniqueDB and main.uniqueDB.list or {}
	for _, gi in ipairs(G.GearAt(stage, lvl)) do
		local raw
		if gi.unique then
			for fullName, item in pairs(db) do
				if (item.title or ""):lower() == gi.unique:lower() or fullName:lower():find(gi.unique:lower(), 1, true) == 1 then
					raw = item.raw or (item.BuildRaw and item:BuildRaw())
					break
				end
			end
		end
		if not raw and gi.base ~= "" then raw = "Rarity: Normal\n" .. gi.base end
		if raw and iset[gi.slot] then
			local ok, item = pcall(getMake(), "Item", raw)
			if ok and item and item.base then
				if item.BuildModList then item:BuildModList() end
				it:AddItem(item, true)
				iset[gi.slot].selItemId = item.id
			end
		end
	end
	G.itemSetId = iset.id
	build.buildFlag = true
end

local saved
function G.Show(kind)
	local build = currentBuild()
	if not build then return end
	if not saved then saved = { spec = build.treeTab.activeSpec, skills = build.skillsTab.activeSkillSetId, items = build.itemsTab.activeItemSetId } end
	local ok, err = pcall(G.MakeSets, build)
	if not ok then G.status = "세트 만들기 오류: " .. tostring(err) return end
	main:ClosePopup()
	if kind == "TREE" then build.treeTab:SetActiveSpec(G.specIdx) build.viewMode = "TREE"
	elseif kind == "SKILLS" then build.skillsTab:SetActiveSkillSet(G.skillSetId) build.viewMode = "SKILLS"
	elseif kind == "ITEMS" then build.itemsTab:SetActiveItemSet(G.itemSetId) build.viewMode = "ITEMS" end
	build.buildFlag = true
end

function G.ShowMine()
	local build = currentBuild()
	if not build or not saved then return end
	main:ClosePopup()
	pcall(function()
		build.treeTab:SetActiveSpec(saved.spec)
		build.skillsTab:SetActiveSkillSet(saved.skills)
		build.itemsTab:SetActiveItemSet(saved.items)
	end)
	saved = nil
	build.buildFlag = true
end

-- ---------------------------------------------------------------- text for the AI coach

function G.ContextText(build) return G.WithAutoStage(G._ContextTextAuto, build) end

function G._ContextTextAuto(build)
	local stage = G.Stage(build)
	if not stage then return nil end
	local lvl = charLevel(build)
	local out = { s_format("[GUIDE FILE] %s — stage '%s' (from level %d). Stages: ", G.group.name, stage.label, stage.startLevel) }
	local names = {}
	for _, s in ipairs(G.group.stages) do t_insert(names, s.label .. "@" .. s.startLevel) end
	out[1] = out[1] .. t_concat(names, ", ") .. ". Link: " .. tostring(G.group.link)
	local steps = G.Steps(build)
	local nextNodes = {}
	for _, s in ipairs(steps) do
		if not s.node.alloc and #nextNodes < 15 then t_insert(nextNodes, (s.step and ("#" .. s.step .. " ") or "[asc] ") .. tostring(s.node.dn)) end
	end
	t_insert(out, "Guide passives still to take, in order: " .. t_concat(nextNodes, ", "))
	local off = {}
	for i, n in ipairs(G.OffGuide(build)) do if i <= 10 then t_insert(off, tostring(n.dn)) end end
	if #off > 0 then t_insert(out, "Allocated but not in this guide stage: " .. t_concat(off, ", ")) end
	local sk = {}
	for _, e in ipairs(G.SkillsAt(build, stage, lvl)) do
		local sup = {}
		for _, s in ipairs(e.supports) do t_insert(sup, s.name) end
		t_insert(sk, e.name .. (#sup > 0 and (" + " .. t_concat(sup, ", ")) or ""))
	end
	t_insert(out, "Guide skills at this level: " .. t_concat(sk, " | "))
	local gear = {}
	for _, g in ipairs(G.GearAt(stage, lvl)) do
		t_insert(gear, s_format("%s: %s%s [%s]", g.slot, g.unique and (g.unique .. " / ") or "", g.base, t_concat(g.priority, "; ")))
	end
	t_insert(out, "Guide gear: " .. t_concat(gear, " || "))
	local nl = {}
	for _, e in ipairs(G.NeedPlan(build)) do
		local sl = {}
		for j, x in ipairs(e.slots) do if j <= 3 then t_insert(sl, x.slot) end end
		t_insert(nl, e.need.key .. " short by " .. tostring(m_floor(e.need.amount)) .. (#sl > 0 and (" (can roll on: " .. t_concat(sl, ", ") .. ")") or ""))
	end
	if #nl > 0 then
		t_insert(out, "CURRENT DEFICITS (from PoB calc): " .. t_concat(nl, "; ") .. ". 추천은 부위·노드·젬을 따로 보지 말고, 이 부족분을 서로 겹치지 않게 나눠 메우는 조합으로 제시하라 (예: 반지는 화염, 허리띠는 냉기, 다음 노드로 힘).")
	end
	t_insert(out, "가이드 파일의 패시브 순서·스킬·장비가 기준이다. 이걸 그대로 반복하지 말고, 현재 캐릭터와의 차이, 지금 살 것/모을 것/파밍을 구체적으로 조언하라.")
	return t_concat(out, "\n")
end

-- ---------------------------------------------------------------- to-do rules
-- "When X happens -> look at Y". The state the user last confirmed is kept;
-- anything that changed since then becomes a to-do with the place to look.
G.seen = nil
local function snapshot(build)
	local st = G.Stage(build)
	local skills = {}
	for _, e in ipairs(st and G.SkillsAt(build, st, charLevel(build)) or {}) do
		t_insert(skills, e.name)
		for _, sp in ipairs(e.supports) do t_insert(skills, sp.name) end
	end
	local C = _G.PoBKoreanCoach
	local needs = {}
	for _, n in ipairs(G.Needs(build)) do t_insert(needs, n.key) end
	local slots = {}
	for slot, ss in pairs(G.SlotStatus(build)) do slots[slot] = { item = ss.item, reached = ss.reached, got = ss.got } end
	local needAmt = {}
	for _, n in ipairs(G.Needs(build)) do needAmt[n.key] = m_floor(n.amount) end
	return { level = charLevel(build), stage = st and st.label, skills = skills, coach = C and C.updated,
		needs = t_concat(needs, ","), filter = G.filterSig, slots = slots, needAmt = needAmt }
end

function G.Todos(build) return G.WithAutoStage(G._TodosAuto, build) end

function G._TodosAuto(build)
	if not build or not G.group then return {} end
	local cur = snapshot(build)
	if not G.seen then
		local raw = G._readSetting and G._readSetting("ko_guide_seen.txt")
		G.seen = raw and require("dkjson").decode(raw) or cur
	end
	local seen, todo = G.seen, {}
	local steps = G.Steps(build)
	local nowSteps, attr = 0, nil
	for _, s in ipairs(steps) do
		if not s.node.alloc and s.now then nowSteps = nowSteps + 1 attr = attr or s.attr end
	end
	-- rule 1: points to spend -> tree tab
	if nowSteps > 0 then
		t_insert(todo, s_format("^x33FF77[트리]^7 패시브 %d개 찍기 — 트리 탭 초록 번호 순서대로%s", nowSteps, attr and (" (능력치는 " .. attr .. ")") or ""))
	end
	-- rule 2: guide stage changed -> respec + new sets
	if seen.stage and cur.stage ~= seen.stage then
		t_insert(todo, s_format("^xFFD700[단계]^7 가이드가 '%s' 단계로 넘어감 — 빨간 X 노드 리스펙, 가이드 트리·스킬 보기 확인", stageName(cur.stage or "")))
	end
	-- rule 3: new skills or supports for this level
	local had = {}
	for _, n in ipairs(seen.skills or {}) do had[n] = true end
	local new = {}
	for _, n in ipairs(cur.skills) do if not had[n] then had[n] = true t_insert(new, T(n)) end end
	if #new > 0 and seen.level then
		t_insert(todo, "^x1EC8C8[젬]^7 이 레벨에 새로 쓸 젬: " .. t_concat(new, ", ") .. " — 미가공 젬 나오면 이걸로")
	end
	-- rule 4: something is short -> target rolls
	local plan = G.NeedPlan(build)
	if #plan > 0 then
		local e = plan[1]
		local where = {}
		for i, sl in ipairs(e.slots) do if i <= 2 then t_insert(where, T(sl.slot)) end end
		t_insert(todo, s_format("^xFF9050[장비]^7 %s — %s에서 노리기 (목표 템 수치 화면에 부위별 수치)", e.need.text, #where > 0 and t_concat(where, ", ") or "레벨업·패시브"))
	end
	-- rule 5: level up since last check -> look at target rolls once
	if seen.level and cur.level > seen.level then
		t_insert(todo, s_format("^xFFD700[레벨 %d]^7 목표 템 수치가 올라갔어요 — 마을에서 '목표 템 수치'로 △·✗ 부위 확인", cur.level))
	end
	-- rule 8: gear changed -> reached / progress and the next goal
	local seenSlots = seen.slots or {}
	for slot, ss in pairs(G.SlotStatus(build)) do
		local before = seenSlots[slot] or {}
		if ss.item and (ss.item ~= before.item or ss.reached > (before.reached or 0)) and ss.total > 0 then
			if ss.reached >= ss.total then
				t_insert(todo, s_format("^x33FF77[달성]^7 %s 목표 다 채움 (%s) — 다음 목표: %s", T(slot), T(ss.item),
					ss.nextGoal and ss.nextGoal.text or "이 단계 최고치"))
			else
				t_insert(todo, s_format("^x70C0FF[진행]^7 %s %d/%d 달성 (%s) — 남은 것: %s", T(slot), ss.reached, ss.total, T(ss.item), t_concat(ss.missing, ", ")))
			end
		end
	end
	-- rule 9: options gained (even when the slot is not complete)
	for slot, ss in pairs(G.SlotStatus(build)) do
		local before = {}
		for _, n in ipairs((seenSlots[slot] or {}).got or {}) do before[n] = true end
		local newGot = {}
		for _, n in ipairs(ss.got or {}) do if not before[n] then t_insert(newGot, n) end end
		if #newGot > 0 and seen.slots then
			t_insert(todo, s_format("^x33FF77[옵션]^7 %s에서 %s 확보", T(slot), t_concat(newGot, "·")))
		end
	end
	local nowAmt = {}
	for _, n in ipairs(G.Needs(build)) do nowAmt[n.key] = m_floor(n.amount) end
	if G.resetNeedBaseline then
		G.resetNeedBaseline = nil
		seen.needAmt = nowAmt
		if G._writeSetting then G._writeSetting("ko_guide_seen.txt", require("dkjson").encode(seen)) end
	end
	for key, was in pairs(seen.needAmt or {}) do
		local now = nowAmt[key] or 0
		if now < was then
			local KO = { Fire = "화염 저항", Cold = "냉기 저항", Lightning = "번개 저항", Chaos = "카오스 저항", Spirit = "정신력", Life = "생명력", Str = "힘", Dex = "민첩", Int = "지능" }
			t_insert(todo, now == 0 and s_format("^x33FF77[옵션]^7 %s 부족분 다 메움 (%d → 0)", KO[key] or key, was)
				or s_format("^x33FF77[옵션]^7 %s 부족 %d → %d (%d 메움)", KO[key] or key, was, now, was - now))
		end
	end
	-- rule 10: market says cheap -> buy; otherwise farm/craft (from the last price check)
	local stage = G.Stage(build)
	for _, e in ipairs(stage and G.TargetsAt(build, stage, charLevel(build)) or {}) do
		local p = G.prices and G.prices[e.slot]
		local r = p and p.res
		local ss = G.SlotStatus(build)[e.slot]
		if r and ss and ss.reached < ss.total then
			if (r.count or 0) > 0 and BUY_MAX[r.currency] and r.amount <= BUY_MAX[r.currency] then
				t_insert(todo, s_format("^xFFD700[구매]^7 %s: 목표 수치 템이 %s %s — 줍는 것보다 사는 게 빨라요 (거래소)", T(e.slot), tostring(r.amount), curName(r.currency)))
			end
		end
	end
	-- rule 6: new AI coaching
	if cur.coach and cur.coach ~= seen.coach then
		t_insert(todo, "^x8888FF[코치]^7 AI 코치 새 조언 (" .. tostring(cur.coach) .. ") — 'AI 코치' 버튼")
	end
	-- rule 7: filter changed
	if cur.filter and seen.filter and cur.filter ~= seen.filter then
		t_insert(todo, "^xE6C83C[필터]^7 필터가 새로 만들어짐 — 폰에 '저장할까요?' 오면 '응', 엑박에서 필터 다시 불러오기")
	end
	G.todoCount = #todo
	return todo
end

function G.MarkSeen(build)
	G.seen = snapshot(build)
	if G._writeSetting then G._writeSetting("ko_guide_seen.txt", require("dkjson").encode(G.seen)) end
	G.todoCount = 0
end

-- ---------------------------------------------------------------- panel

local gemColor = { [1] = "^xE05030", [2] = "^x70FF70", [3] = "^x7070FF" }
local function chip(name, gem)
	local c = gem and gem.grantedEffect and gem.grantedEffect.color
	return (gemColor[c] or "^7") .. T(name) .. "^7"
end

local function targetLines(build)
	local L = {}
	local function add(s) t_insert(L, s) end
	local stage = G.Stage(build)
	if not stage then return L end
	local lvl = viewLevel(build, stage)
	if lvl ~= charLevel(build) then add(s_format("^x8888FF미리보기: %s 단계를 레벨 %d 기준으로 보여줘요 ('레벨 자동'을 누르면 지금 레벨로)", stageName(stage.label), lvl)) end
	local targets = G.TargetsAt(build, stage, lvl)
	needLines(build, add, false)
	add("")
	add(s_format("^xFFD700레벨 %d 기준 목표 ^8(이 수치 이상이면 좋은 템 · ▸ 다음 등급은 그 지역 레벨부터)", lvl))
	local bases, seenB = {}, {}
	for _, e in ipairs(targets) do
		if not seenB[e.base] then
			seenB[e.base] = true
			if tooHigh(e, lvl) then
				t_insert(bases, s_format("^8%s(Lv%d부터)^7", T(e.base), e.baseLevel))
			else
				t_insert(bases, s_format("%s(ilvl %d+)", T(e.base), neededIlvl(e)))
			end
		end
	end
	add("^x70C0FF모을 베이스: ^7" .. t_concat(bases, ", "))
	add("^8흰색·파란색으로 주워서 상자에 모으세요. 제작 재료로 쓰거나, 아이템 레벨 높은 건 팔 수 있어요.")
	add("")
	for _, e in ipairs(targets) do
		local decision, steps = G.Decision(e)
		local baseNote = tooHigh(e, lvl) and s_format("^xFF9050(베이스 Lv%d — 지금은 아무 %s나)", e.baseLevel, T(e.slot):gsub("%s*%d+$", "")) or s_format("^8(베이스 Lv%d)", e.baseLevel)
		local eq = equippedItem(build, e.slot)
		local fill = G.slotNeeds and G.slotNeeds[e.slot]
		add(s_format("^xFFD700%s ^7%s %s  %s", T(e.slot), T(e.base), baseNote, decision or "^8['시세 확인'을 누르면 살지/만들지 알려줘요]"))
		local ss = G.SlotStatus and G.SlotStatus(build)[e.slot]
		add(s_format("   ^8장착 중: ^7%s%s%s", eq and T(eq.title or eq.name or eq.baseName or "?") or "^8없음",
			ss and ss.total > 0 and (ss.reached >= ss.total and s_format("  ^x33FF77✓ %d/%d 달성", ss.reached, ss.total) or s_format("  ^xFF9050%d/%d 달성", ss.reached, ss.total)) or "",
			fill and ("   ^xFF9050이 부위로 메울 것: " .. t_concat(fill, ", ")) or ""))
		for _, st in ipairs(e.stats) do
			local name = T(st.text):gsub("%s*[%+%-]?#%%?", ""):gsub("^%s+", "")
			if st.any then name = name .. " ^8(아무 하나)" end
			local cur = st.best and s_format("^7≥ %s ^8(지금 최고 %s–%s)", fmtNum(st.best.lo), fmtNum(st.best.lo), fmtNum(st.best.hi)) or "^8아직 안 나옴"
			local nx = st.nextT and s_format("  ^8▸ Lv%d부터 %s–%s", st.nextT.level, fmtNum(st.nextT.lo), fmtNum(st.nextT.hi)) or ""
			local have = statOn(equippedItem(build, e.slot), st.text)
			local mark
			if have and st.best and have >= st.best.lo then
				mark = s_format("^x33FF77✓ 달성 (지금 %s)", fmtNum(have))
			elseif have then
				mark = s_format("^xFF9050△ 지금 %s — %s 이상짜리 찾기", fmtNum(have), st.best and fmtNum(st.best.lo) or "?")
			else
				mark = st.best and "^x888888✗ 없음" or ""
			end
			add(s_format("   %s%s  %s  %s%s", (have and st.best and have >= st.best.lo) and "^x33FF77" or "^7", name, mark, cur, nx))
		end
		local decision, steps = G.Decision(e)
		if decision and not decision:find("지금 사세요", 1, true) then add("   ^8만들기: ^7" .. steps) end
	end
	return L
end

G._targetLines = function(b) return targetLines(b) end
local function panelLines(build)
	if G.view == "target" then return targetLines(build) end
	local L = {}
	local function add(s) t_insert(L, s) end
	local stage = G.Stage(build)
	if not stage then return L end
	local lvl = charLevel(build)
	local steps, _, missing = G.Steps(build)
	if not loadPassiveIds() then
		add("^xFF9050패시브 ID 데이터를 아직 못 받았어요. 잠시 후 다시 열어보세요.")
	end
	if viewLevel(build, stage) ~= lvl then
		add(s_format("^x8888FF미리보기: %s 단계 (레벨 %d부터) ^8— 패시브 %d단계, '가이드 트리 보기'로 모양 확인. 지금 찍을 노드는 '레벨 자동'에서 보여요.", stageName(stage.label), stage.startLevel, #stage.passives))
		add("")
		goto skipPassives
	end
	do
	local total, done, nowCount = 0, 0, 0
	for _, s in ipairs(steps) do
		if s.step then total = m_max(total, s.step) end
		if s.node.alloc then done = done + 1 elseif s.now then nowCount = nowCount + 1 end
	end
	add(s_format("^xFFD700레벨 %d ^7· 패시브 포인트 %d · 가이드 %d/%d 단계 찍음", lvl, availablePoints(build), done, #steps))
	local okT, todos = pcall(G.Todos, build)
	if okT and #todos > 0 then
		add("^xFFD700지금 할 일 ^8(확인했으면 아래 '할 일 확인' 버튼)")
		for _, t in ipairs(todos) do add("  " .. t) end
		add("")
	end
	pcall(needLines, build, add, true)
	local cfg = build.configTab and build.configTab.input
	local pen = cfg and cfg.resistancePenalty
	if lvl < 65 and (pen == nil or pen == -60) then
		add("^xFF9050저항이 -60%로 보이면: 설정 탭 '원소 저항 페널티'를 지금 막(1장 = 0%)으로 바꾸세요. PoB 기본값은 엔드게임이에요.")
	end
	if nowCount > 0 then
		add(s_format("^x33FF77지금 %d개 더 찍을 수 있어요 ^8(트리에 초록 번호)", nowCount))
	else
		add("^8지금 찍을 노드 없음. 다음 노드는 트리에 회색 번호로 보여요.")
	end
	local names = {}
	for _, s in ipairs(steps) do
		if not s.node.alloc and #names < 8 then
			t_insert(names, (s.now and "^x33FF77" or "^xAAAAAA") .. (s.step and (s.step .. ".") or "전직 ") .. T(s.node.dn) .. (s.attr and ("(" .. s.attr .. ")") or "") .. "^7")
		end
	end
	if #names > 0 then add(t_concat(names, "  ")) end
	for _, st in ipairs(steps) do
		if not st.node.alloc and st.attr then
			add(s_format("^8능력치 노드는 찍을 때 고르는 거예요 → ^x33FF77%s^8 고르세요 (%s)", st.attr, st.why or ""))
			break
		end
	end
	local off = G.OffGuide(build)
	if #off > 0 then
		local on = {}
		for i, n in ipairs(off) do if i <= 6 then t_insert(on, T(n.dn)) end end
		add(s_format("^xFF5050가이드에 없는 노드 %d개 ^8(트리에 빨간 X, 리스펙 후보): ^7%s", #off, t_concat(on, ", ")))
	end
	if missing and missing > 0 then add(s_format("^8트리에서 못 찾은 가이드 노드 %d개 (버전 차이)", missing)) end
	add("")
	end
	::skipPassives::
	local vlvl = viewLevel(build, stage)
	add(vlvl ~= lvl and s_format("^xFFD700%s 단계 스킬 ^8(레벨 %d 기준 미리보기)", stageName(stage.label), vlvl) or "^xFFD700지금 쓸 스킬 ^8(젬 레벨은 대략값)")
	for _, e in ipairs(G.SkillsAt(build, stage, vlvl)) do
		local sup = {}
		for _, s in ipairs(e.supports) do t_insert(sup, chip(s.name, s.gem)) end
		add("  " .. chip(e.name, e.gem) .. (#sup > 0 and ("  ^8+ ^7" .. t_concat(sup, ", ")) or ""))
	end
	add("")
	add("^xFFD700장비 ^8(우선순위 앞쪽 3개)")
	for _, g in ipairs(G.GearAt(stage, vlvl)) do
		local pr = {}
		for i, p in ipairs(g.priority) do if i <= 3 then t_insert(pr, T(p)) end end
		add(s_format("  ^8%s ^7%s%s  ^8%s", T(g.slot), g.unique and ("^xAF6025" .. T(g.unique) .. " ^8/ ^7") or "", T(g.base), t_concat(pr, " · ")))
	end
	return L
end

local function guideUrlPopup()
	local C = _G.PoBKoreanCoach
	if C and C.OpenGuideUrlPopup then C.OpenGuideUrlPopup() end
end

function G.OpenPopup()
	G.Init()
	local mk = getMake()
	local build = currentBuild()
	local controls = {}
	local W = 900
	local function reopen() main:ClosePopup() G.OpenPopup() end
	local y = 18
	if not G.group then
		local groups = G.groups or {}
		t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, "^7다운로드 폴더에서 찾은 가이드 파일 (.build)"))
		y = y + 26
		for i, g in ipairs(groups) do
			if i > 8 then break end
			local labels = {}
			for _, s in ipairs(g.stages) do t_insert(labels, s.label) end
			controls["g" .. i] = mk("ButtonControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 120, 20 }, "불러오기", function() G.Use(g) reopen() end)
			t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 150, y + 2, 0, 16 }, s_format("^7%s ^8(%s)", g.name, t_concat(labels, ", "))))
			y = y + 26
		end
		if #groups == 0 then
			t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, "^8없어요. maxroll 플래너 등에서 'Export to game (.build)'로 받아 다운로드 폴더에 두세요."))
			y = y + 24
		end
		y = y + 8
		controls.rescan = mk("ButtonControl", nil, { -110, y, 120, 20 }, "다시 찾기", function() G.Scan() reopen() end)
		controls.url = mk("ButtonControl", nil, { 20, y, 120, 20 }, "주소로 설정", function() main:ClosePopup() guideUrlPopup() end)
		controls.close = mk("ButtonControl", nil, { 150, y, 80, 20 }, "닫기", function() main:ClosePopup() end)
		main:OpenPopup(W, y + 34, "가이드", controls, nil, nil, "close")
		return
	end
	local g = G.group
	local cur, curIdx = G.Stage(build)
	-- stage tabs
	local x = 20
	for i, s in ipairs(g.stages) do
		local label = s_format("%s ^8%d+", stageName(s.label), s.startLevel)
		local w = m_max(110, DrawStringWidth(14, "VAR", stageName(s.label)) + 50)
		local b = mk("ButtonControl", { "TOPLEFT", nil, "TOPLEFT" }, { x, y, w, 22 }, label, function()
			G.stageManual = i
			G.stagePick[s.startLevel] = i
			G.cache = nil
			reopen()
		end)
		b.locked = function() return curIdx == i end
		controls["st" .. i] = b
		x = x + w + 6
	end
	controls.auto = mk("ButtonControl", { "TOPLEFT", nil, "TOPLEFT" }, { x, y, 90, 22 }, function()
		return G.stageManual and "레벨 자동" or "^x33FF77레벨 자동"
	end, function() G.stageManual = nil G.cache = nil reopen() end)
	y = y + 30
	t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 14 }, function()
		if G.priceTotal and G.priceTotal > 0 and (G.priceDone or 0) < G.priceTotal then
			local n, d = G.priceTotal, G.priceDone or 0
			local spin = ({ "◐", "◓", "◑", "◒" })[m_floor(os.clock() * 6) % 4 + 1]
			return s_format("^x33FF77%s 시세 확인 중 %s%s ^7%d/%d ^8(%d초) — 거래소 요청 제한 때문에 천천히 와요",
				spin, string.rep("■", d), string.rep("□", n - d), d, n, os.time() - (G.priceStarted or os.time()))
		end
		if G.priceAfterLeague then
			local spin = ({ "◐", "◓", "◑", "◒" })[m_floor(os.clock() * 6) % 4 + 1]
			return "^x33FF77" .. spin .. " ^7" .. G.status
		end
		return "^8" .. (G.status ~= "" and G.status or (g.name .. "  " .. tostring(g.link or "")))
	end))
	y = y + 22
	for _, line in ipairs(panelLines(build)) do
		if y > 640 then break end
		t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, line))
		y = y + 18
	end
	y = y + 12
	controls.vt = mk("ButtonControl", nil, { -330, y, 140, 22 }, "가이드 트리 보기", function() G.Show("TREE") end)
	controls.vs = mk("ButtonControl", nil, { -180, y, 140, 22 }, "가이드 스킬 보기", function() G.Show("SKILLS") end)
	controls.vi = mk("ButtonControl", nil, { -30, y, 140, 22 }, "가이드 장비 보기", function() G.Show("ITEMS") end)
	controls.mine = mk("ButtonControl", nil, { 130, y, 160, 22 }, "내 세트로 돌아가기", function() G.ShowMine() end)
	if G.view == "target" then
		controls.price = mk("ButtonControl", nil, { 300, y, 110, 22 }, "^x33FF77시세 확인", function() G.PriceTargets(build) reopen() end)
	end
	controls.mine.enabled = function() return saved ~= nil end
	y = y + 30
	controls.tree = mk("ButtonControl", nil, { -210, y, 130, 20 }, function()
		return G.showOnTree and "트리 번호: 켜짐" or "트리 번호: 꺼짐"
	end, function()
		G.showOnTree = not G.showOnTree
		if G.showOnTree and build then build.viewMode = "TREE" main:ClosePopup() end
	end)
	controls.other = mk("ButtonControl", nil, { -70, y, 130, 20 }, function()
		return G.view == "target" and "^x33FF77지금 할 것 보기" or "^x33FF77목표 템 수치"
	end, function() G.view = (G.view == "target") and nil or "target" reopen() end)
	controls.filter = mk("ButtonControl", nil, { -350, y, 130, 20 }, "아이템 필터", function()
		main:ClosePopup()
		G.OpenFilterPopup(nil)
	end)
	controls.coach = mk("ButtonControl", nil, { 70, y, 130, 20 }, "AI 코치", function()
		main:ClosePopup()
		local C = _G.PoBKoreanCoach
		if C then C.OpenDashboard(true) end
	end)
	controls.other2 = mk("ButtonControl", nil, { 210, y, 130, 20 }, "다른 가이드", function() G.group = nil G.Scan() reopen() end)
	controls.close = mk("ButtonControl", nil, { 350, y, 130, 20 }, "닫기", function() main:ClosePopup() end)
	y = y + 26
	controls.syncOn = mk("ButtonControl", nil, { -280, y, 200, 20 }, function()
		return G.SyncOn() and "^x33FF77캐릭터 자동 갱신: 켜짐 (10분)" or "캐릭터 자동 갱신: 꺼짐"
	end, function() G.SetSyncOn(not G.SyncOn()) end)
	controls.syncChar = mk("ButtonControl", nil, { -60, y, 220, 20 }, function()
		return "갱신할 캐릭터: " .. tostring(G.SyncChar() or "선택 ▸")
	end, function() G.NextSyncChar(build) end)
	controls.seen = mk("ButtonControl", nil, { 350, y, 120, 20 }, function()
		return (G.todoCount or 0) > 0 and s_format("^x33FF77할 일 확인 (%d)", G.todoCount) or "할 일 없음"
	end, function() G.MarkSeen(build) reopen() end)
	controls.syncNow = mk("ButtonControl", nil, { 150, y, 180, 20 }, function()
		return G.syncStatus and G.syncStatus:find("중", 1, true) and "^x8888FF갱신 중..." or "지금 캐릭터 갱신"
	end, function() G.SyncNow(build) end)
	main:OpenPopup(W, y + 34, "가이드 · " .. g.name, controls, nil, nil, "close")
end

-- ---------------------------------------------------------------- character sync
-- Re-imports the chosen character (tree, jewels, items, skills) so level,
-- guide stage and filter follow the game. Every 10 minutes when on, or on
-- the remote command sync_char.
function G._readSetting(name)
	if not userDir then return nil end
	local f = io.open(userDir .. "/" .. name, "r")
	if not f then return nil end
	local v = f:read("*l")
	f:close()
	return v
end
function G._writeSetting(name, v)
	if not userDir then return end
	local f = io.open(userDir .. "/" .. name, "w")
	if f then f:write(v or "") f:close() end
end

G.syncInterval = 10 * 60
function G.SyncChar() return G.syncCharName or G._readSetting("ko_sync_char.txt") end
function G.SyncOn()
	if G.syncEnabled == nil then G.syncEnabled = G._readSetting("ko_sync_on.txt") == "1" end
	return G.syncEnabled
end
function G.SetSyncOn(on) G.syncEnabled = on G._writeSetting("ko_sync_on.txt", on and "1" or "0") end

-- cycle the character to sync through the Import tab's list
function G.NextSyncChar(build)
	local cs = build.importTab and build.importTab.controls.charSelect
	if not cs or not cs.list or #cs.list == 0 then
		if build.importTab and build.importTab.DownloadCharacterList then pcall(build.importTab.DownloadCharacterList, build.importTab) end
		G.status = "캐릭터 목록 불러오는 중... 잠시 후 다시 누르세요"
		return
	end
	local cur, idx = G.SyncChar(), 0
	for i, e in ipairs(cs.list) do if e.char and e.char.name == cur then idx = i end end
	local e = cs.list[idx % #cs.list + 1]
	G.syncCharName = e.char.name
	G._writeSetting("ko_sync_char.txt", e.char.name)
	G.status = s_format("자동 갱신 캐릭터: %s (Lv%s, %s)", e.char.name, tostring(e.char.level), tostring(e.char.league))
end

-- PoB guesses the act from passive points and quest rewards and often lands
-- on "Endgame" for a fresh character; during the campaign use the level.
function G.FixResistPenalty(build, level)
	level = tonumber(level) or charLevel(build)
	local idx = level < 16 and 1 or level < 29 and 2 or level < 41 and 3 or level < 52 and 4 or level < 58 and 5 or level < 65 and 6 or 7
	local ctl = build.configTab and build.configTab.varControls and build.configTab.varControls.resistancePenalty
	if ctl and ctl.SetSel and (ctl.selIndex or 7) > idx then
		ctl:SetSel(idx)
		build.buildFlag = true
		-- a settings change is not progress: restart the shortfall baseline
		G._memo = nil
		G.resetNeedBaseline = true
	end
end

function G.SyncNow(build)
	local imp = build and build.importTab
	if not imp then return end
	local cs = imp.controls.charSelect
	if not cs.list or #cs.list == 0 then
		G.syncPending = true
		if not G.listAsked or os.time() - G.listAsked > 60 then
			G.listAsked = os.time()
			pcall(imp.DownloadCharacterList, imp)
		end
		G.syncStatus = "캐릭터 목록 불러오는 중"
		return
	end
	local want = G.SyncChar()
	if want then
		for i, e in ipairs(cs.list) do if e.char and e.char.name == want then cs.selIndex = i end end
	end
	local e = cs.list[cs.selIndex or 1]
	if not e then return end
	G.syncPending = nil
	G.lastSync = os.time()
	G.syncStatus = "캐릭터 갱신 중: " .. tostring(e.char.name)
	-- never import over a guide set: switch back to the user's own sets first
	pcall(G.ShowMine)
	imp:DownloadCharacter(function(charData)
		if type(charData) ~= "table" then G.syncStatus = "캐릭터 갱신 실패" return end
		local ok1, e1 = pcall(imp.ImportPassiveTreeAndJewels, imp, charData)
		local ok2, e2 = pcall(imp.ImportItemsAndSkills, imp, charData)
		pcall(G.FixResistPenalty, build, charData.level)
		G.cache = nil
		G.syncStatus = s_format("%s 캐릭터 갱신 %s (Lv%s)%s", os.date("%H:%M"), tostring(charData.name), tostring(charData.level),
			(ok1 and ok2) and "" or (" 일부 실패: " .. tostring(e1 or e2)))
		if build.SaveDBFile and build.dbFileName then pcall(build.SaveDBFile, build) end
		local A = _G.PoBKoreanAdvisor
		if A then A.lastChar = charData pcall(A.currentLeague) end
	end)
end

local function tickSync()
	local build = currentBuild()
	if not build then return end
	if G.syncPending then
		local cs = build.importTab and build.importTab.controls.charSelect
		if cs and cs.list and #cs.list > 0 then G.SyncNow(build) end
		return
	end
	if G.SyncOn() and os.time() - (G.lastSync or 0) >= G.syncInterval then
		G.SyncNow(build)
	end
end

-- ---------------------------------------------------------------- remote control
-- Lets Claude drive these features when clicks cannot reach the window:
-- one command per line in ~/Downloads/.pob_cmd (whitelisted names only, no
-- code is run), state written to ~/Downloads/.pob_status.txt.
local CMD_FILE = home and (home .. "/Downloads/.pob_cmd")
local STATUS_FILE = home and (home .. "/Downloads/.pob_status.txt")

local function writeStatus(extra)
	if not STATUS_FILE then return end
	local build = currentBuild()
	local A = _G.PoBKoreanAdvisor
	local C = _G.PoBKoreanCoach
	local L = { "time " .. os.date("%H:%M:%S") }
	local top = main and main.popups and main.popups[1]
	t_insert(L, "popup " .. tostring(top and top.title))
	if build then
		t_insert(L, s_format("build %s lvl %s view %s", tostring(build.buildName), tostring(build.characterLevel), tostring(build.viewMode)))
		local st = G.Stage(build)
		t_insert(L, "guide " .. tostring(G.group and G.group.name) .. " stage " .. tostring(st and st.label))
	end
	t_insert(L, "league " .. tostring(A and A.currentLeague and A.currentLeague()))
	t_insert(L, "advisor " .. tostring(A and A.status))
	t_insert(L, "guideStatus " .. tostring(G.status))
	t_insert(L, "coach " .. tostring(C and C.status))
	t_insert(L, s_format("sync %s char %s : %s", G.SyncOn() and "on" or "off", tostring(G.SyncChar()), tostring(G.syncStatus)))
	t_insert(L, "filterSig " .. tostring(G.filterSig))
	if build then
		local okT, todos = pcall(G.Todos, build)
		if okT then for _, t in ipairs(todos) do t_insert(L, "  todo " .. t:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")) end end
	end
	t_insert(L, s_format("prices %s/%s", tostring(G.priceDone), tostring(G.priceTotal)))
	for slot, p in pairs(G.prices or {}) do
		local r = p.res
		t_insert(L, s_format("  %s: %s", slot, p.pending and "pending" or p.err or (r and (r.count == 0 and "no listings" or s_format("%s %s (min %s, n=%s)", tostring(r.amount), tostring(r.currency), tostring(r.min), tostring(r.count)))) or "?"))
	end
	if A and A.results then
		for _, row in ipairs(A.results) do
			t_insert(L, s_format("  item %s -> %s %s", tostring(row.name), tostring(A.finalVerdict and A.finalVerdict(row)), t_concat(row.reasons or {}, "; ")))
		end
	end
	if extra then G.lastRemote = os.date("%H:%M:%S ") .. extra end
	if G.lastRemote then t_insert(L, "last " .. G.lastRemote) end
	local f = io.open(STATUS_FILE, "w")
	if f then f:write(t_concat(L, "\n") .. "\n") f:close() end
end
G.WriteStatus = writeStatus

local REMOTE = {
	open_guide = function() main:ClosePopup() G.OpenPopup() end,
	close_popup = function() main:ClosePopup() end,
	view_target = function() G.view = "target" main:ClosePopup() G.OpenPopup() end,
	view_now = function() G.view = nil main:ClosePopup() G.OpenPopup() end,
	price = function(b) G.PriceTargets(b) end,
	advisor_refresh = function() local A = _G.PoBKoreanAdvisor if A then A.refresh() end end,
	advisor_open = function() local A = _G.PoBKoreanAdvisor if A then main:ClosePopup() A.OpenPopup() end end,
	coach_open = function() local C = _G.PoBKoreanCoach if C then main:ClosePopup() C.OpenDashboard() end end,
	filter_open = function() main:ClosePopup() G.OpenFilterPopup(nil) end,
	filter_make = function(b) G.SaveFilter(b) main:ClosePopup() G.OpenFilterPopup(G.BuildFilter(b), "방금 만든 가이드 필터") end,
	show_tree = function() G.Show("TREE") end, show_skills = function() G.Show("SKILLS") end,
	show_items = function() G.Show("ITEMS") end, show_mine = function() G.ShowMine() end,
	tab_tree = function(b) b.viewMode = "TREE" end, tab_skills = function(b) b.viewMode = "SKILLS" end,
	tab_items = function(b) b.viewMode = "ITEMS" end, tab_calcs = function(b) b.viewMode = "CALCS" end,
	tab_config = function(b) b.viewMode = "CONFIG" end, tab_import = function(b) b.viewMode = "IMPORT" end,
	stage_auto = function() G.stageManual = nil G.cache = nil end,
	stage_1 = function() G.stageManual = 1 G.cache = nil end, stage_2 = function() G.stageManual = 2 G.cache = nil end,
	stage_3 = function() G.stageManual = 3 G.cache = nil end, stage_4 = function() G.stageManual = 4 G.cache = nil end,
	stage_5 = function() G.stageManual = 5 G.cache = nil end,
	status = function() end,
	sync_char = function(b) G.SyncNow(b) end,
	fix_res = function(b) G.FixResistPenalty(b) end,
	todo_seen = function(b) G.MarkSeen(b) main:ClosePopup() G.OpenPopup() end,
	tree_marks = function() G.showOnTree = not G.showOnTree end,
	sync_on = function() G.SetSyncOn(true) end,
	sync_off = function() G.SetSyncOn(false) end,
}

local nextPoll = 0
local function pollRemote()
	if not CMD_FILE or os.clock() < nextPoll then return end
	nextPoll = os.clock() + 1
	local f = io.open(CMD_FILE, "r")
	if not f then
		if G.statusDirtyAt and os.time() - G.statusDirtyAt < 120 then writeStatus() end
		return
	end
	local text = f:read("*a") or ""
	f:close()
	os.remove(CMD_FILE)
	local build = currentBuild()
	local done = {}
	for name in text:gmatch("[%w_]+") do
		local fn = REMOTE[name]
		if fn and build then
			local ok, err = pcall(fn, build)
			t_insert(done, name .. (ok and "" or (" ERROR " .. tostring(err))))
		else
			t_insert(done, name .. " (unknown)")
		end
	end
	G.statusDirtyAt = os.time()
	writeStatus(t_concat(done, ", "))
end

function G.Tick()
	if not G.inited then pcall(G.Init) end
	pcall(hookTree)
	pcall(pollRemote)
	pcall(tickSync)
	do
		local b = currentBuild()
		local A = _G.PoBKoreanAdvisor
		if b and G.group and A and A.currentLeague and A.currentLeague() and (G.pricedLevel ~= charLevel(b)) and not (G.priceTotal and (G.priceDone or 0) < G.priceTotal) then
			G.pricedLevel = charLevel(b)
			pcall(G.PriceTargets, b)
		end
	end
	if os.clock() > (G.nextTodo or 0) then
		G.nextTodo = os.clock() + 15
		local b = currentBuild()
		if b then pcall(G.Todos, b) end
	end
	-- Ctrl+G opens the guide window
	local down = type(IsKeyDown) == "function" and IsKeyDown("CTRL") and IsKeyDown("g")
	if down and not G.keyWasDown and main and #(main.popups or {}) == 0 and currentBuild() then
		pcall(G.OpenPopup)
	end
	G.keyWasDown = down
	local top = main and main.popups and main.popups[1]
	local ours = top and type(top.title) == "string" and top.title:sub(1, #"가이드 ·") == "가이드 ·"
	if G.priceDirty and ours then
		G.priceDirty = false
		main:ClosePopup()
		pcall(G.OpenPopup)
	end
	if G.priceAfterLeague then
		local A = _G.PoBKoreanAdvisor
		if A and A.currentLeague and A.currentLeague() then
			G.priceAfterLeague = nil
			local build = currentBuild()
			if build then pcall(G.PriceTargets, build) end
		elseif os.time() - G.priceAfterLeague > 60 then
			G.priceAfterLeague = nil
			G.status = "리그를 못 알아냈어요. 빌드 가져오기 탭에서 로그인·캐릭터를 확인하세요"
		end
	end
	-- regenerate the filter file when level, stage or AI plan changes
	if G.autoFilter and G.group then
		if G.filterMade == nil and userDir then
			local m = io.open(userDir .. "/ko_filter_on.txt", "r")
			G.filterMade = m ~= nil
			if m then m:close() end
		end
		local build = currentBuild()
		if G.filterMade and build then
			local stage = G.WithAutoStage(G.Stage, build)
			local C = _G.PoBKoreanCoach
			local sig = tostring(stage and stage.label) .. "|" .. charLevel(build) .. "|" .. tostring(C and C.updated)
			if G.filterSig and sig ~= G.filterSig then pcall(G.SaveFilter, build, true) end
			G.filterSig = sig
		end
	end
end

return G

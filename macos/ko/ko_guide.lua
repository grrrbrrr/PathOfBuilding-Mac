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
	return pre and (pre .. " " .. rest) or label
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
			t_insert(s.passives, { id = p.id, note = strip(p.additional_text) })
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
	-- ascendancy nodes count only after the trials (an ascendancy is chosen)
	local ascended = (tonumber(spec.curAscendClassId) or 0) > 0
	for _, p in ipairs(stage.passives) do
		local nodeId = ids[p.id]
		local node = nodeId and spec.nodes[nodeId]
		if node then
			local asc = node.ascendancyName ~= nil
			if not asc and node.type ~= "ClassStart" and node.type ~= "AscendClassStart" then n = n + 1 end
			t_insert(steps, { node = node, step = asc and nil or n, asc = asc, note = p.note, now = (asc and ascended) or (not asc and n <= points) })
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
			local prio, inPrio = {}, false
			for i = 2, #lines do
				local l = lines[i]
				if l:find("Stat Priority", 1, true) then inPrio = true
				elseif inPrio and l:match("^%d+%.%s") then t_insert(prio, (l:gsub("^%d+%.%s*", ""):gsub("^Pseudo%s+", ""):gsub("%s*%(local%)%s*$", "")))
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

function G.TargetsAt(build, stage, lvl)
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
				t_insert(entry.stats, { text = p, any = GROUPS[key] ~= nil, best = best, nextT = nextT })
			end
			t_insert(out, entry)
		end
	end
	return out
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
				local steps = G.Steps(build)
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
							badge(s.node, s.asc and "전직" or tostring(s.step), 0.2, 1, 0.45, "^x33FF77")
						elseif shownNext < 8 then
							shownNext = shownNext + 1
							badge(s.node, tostring(s.step), 0.6, 0.6, 0.6, "^xAAAAAA")
						end
					end
				end
				for _, node in ipairs(G.OffGuide(build)) do badge(node, "X", 1, 0.25, 0.25, "^xFF5050") end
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
		addGroup(st, "가이드 " .. stageName(stage.label), gems)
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

function G.ContextText(build)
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
	t_insert(out, "가이드 파일의 패시브 순서·스킬·장비가 기준이다. 이걸 그대로 반복하지 말고, 현재 캐릭터와의 차이, 지금 살 것/모을 것/파밍을 구체적으로 조언하라.")
	return t_concat(out, "\n")
end

-- ---------------------------------------------------------------- panel

local gemColor = { [1] = "^xE05030", [2] = "^x70FF70", [3] = "^x7070FF" }
local function chip(name, gem)
	local c = gem and gem.grantedEffect and gem.grantedEffect.color
	return (gemColor[c] or "^7") .. T(name) .. "^7"
end

local function fmtNum(n)
	if not n then return "?" end
	return (n == m_floor(n)) and tostring(m_floor(n)) or tostring(n)
end

local function targetLines(build)
	local L = {}
	local function add(s) t_insert(L, s) end
	local stage = G.Stage(build)
	if not stage then return L end
	local lvl = charLevel(build)
	add(s_format("^xFFD700레벨 %d 지역에서 나오는 범위 기준 ^8(최고 등급 하한 이상이면 좋은 템, 다음 등급은 그 지역 레벨부터)", lvl))
	add("^8베이스는 가이드 추천. 이 수치 이상 붙은 레어/마법템을 주워 끼고, 나머지는 버리세요.")
	add("")
	for _, e in ipairs(G.TargetsAt(build, stage, lvl)) do
		add(s_format("^xFFD700%s ^7%s ^8(베이스 Lv%d)", T(e.slot), T(e.base), e.baseLevel))
		for _, st in ipairs(e.stats) do
			local name = T(st.text):gsub("%s*[%+%-]?#%%?", ""):gsub("^%s+", "")
			if st.any then name = name .. " ^8(아무 하나)" end
			local cur = st.best and s_format("^x33FF77≥ %s ^8(지금 최고 %s–%s)", fmtNum(st.best.lo), fmtNum(st.best.lo), fmtNum(st.best.hi)) or "^8아직 안 나옴"
			local nx = st.nextT and s_format("  ^8▸ Lv%d부터 %s–%s", st.nextT.level, fmtNum(st.nextT.lo), fmtNum(st.nextT.hi)) or ""
			add(s_format("   ^7%s  %s%s", name, cur, nx))
		end
	end
	return L
end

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
	local total, done, nowCount = 0, 0, 0
	for _, s in ipairs(steps) do
		if s.step then total = m_max(total, s.step) end
		if s.node.alloc then done = done + 1 elseif s.now then nowCount = nowCount + 1 end
	end
	add(s_format("^xFFD700레벨 %d ^7· 패시브 포인트 %d · 가이드 %d/%d 단계 찍음", lvl, availablePoints(build), done, #steps))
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
			t_insert(names, (s.now and "^x33FF77" or "^xAAAAAA") .. (s.step and (s.step .. ".") or "전직 ") .. T(s.node.dn) .. "^7")
		end
	end
	if #names > 0 then add(t_concat(names, "  ")) end
	local off = G.OffGuide(build)
	if #off > 0 then
		local on = {}
		for i, n in ipairs(off) do if i <= 6 then t_insert(on, T(n.dn)) end end
		add(s_format("^xFF5050가이드에 없는 노드 %d개 ^8(트리에 빨간 X, 리스펙 후보): ^7%s", #off, t_concat(on, ", ")))
	end
	if missing and missing > 0 then add(s_format("^8트리에서 못 찾은 가이드 노드 %d개 (버전 차이)", missing)) end
	add("")
	add("^xFFD700지금 쓸 스킬 ^8(젬 레벨은 대략값)")
	for _, e in ipairs(G.SkillsAt(build, stage, lvl)) do
		local sup = {}
		for _, s in ipairs(e.supports) do t_insert(sup, chip(s.name, s.gem)) end
		add("  " .. chip(e.name, e.gem) .. (#sup > 0 and ("  ^8+ ^7" .. t_concat(sup, ", ")) or ""))
	end
	add("")
	add("^xFFD700장비 ^8(우선순위 앞쪽 3개)")
	for _, g in ipairs(G.GearAt(stage, lvl)) do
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
	controls.mine.enabled = function() return saved ~= nil end
	y = y + 30
	controls.tree = mk("ButtonControl", nil, { -330, y, 140, 20 }, function()
		return G.showOnTree and "트리 번호: 켜짐" or "트리 번호: 꺼짐"
	end, function()
		G.showOnTree = not G.showOnTree
		if G.showOnTree and build then build.viewMode = "TREE" main:ClosePopup() end
	end)
	controls.other = mk("ButtonControl", nil, { -180, y, 140, 20 }, function()
		return G.view == "target" and "^x33FF77지금 할 것 보기" or "^x33FF77목표 템 수치"
	end, function() G.view = (G.view == "target") and nil or "target" reopen() end)
	controls.coach = mk("ButtonControl", nil, { -30, y, 140, 20 }, "AI 코치", function()
		main:ClosePopup()
		local C = _G.PoBKoreanCoach
		if C then C.OpenDashboard(true) end
	end)
	controls.other2 = mk("ButtonControl", nil, { 110, y, 100, 20 }, "다른 가이드", function() G.group = nil G.Scan() reopen() end)
	controls.close = mk("ButtonControl", nil, { 220, y, 100, 20 }, "닫기", function() main:ClosePopup() end)
	main:OpenPopup(W, y + 34, "가이드 · " .. g.name, controls, nil, nil, "close")
end

function G.Tick()
	if not G.inited then pcall(G.Init) end
	pcall(hookTree)
	-- Ctrl+G opens the guide window
	local down = type(IsKeyDown) == "function" and IsKeyDown("CTRL") and IsKeyDown("g")
	if down and not G.keyWasDown and main and #(main.popups or {}) == 0 and currentBuild() then
		pcall(G.OpenPopup)
	end
	G.keyWasDown = down
end

return G

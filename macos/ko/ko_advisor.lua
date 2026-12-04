-- Item advisor ("템 매니저") for Path of Building PoE2, Korean edition.
--
-- Periodically re-downloads the selected character through PoB's own PoE API
-- connection (Import tab), looks at the items in the main inventory and gives
-- each one a verdict:
--   잠깐 끼세요  - equipping it moves the build towards the target build
--                 (Compare tab entry, or just "better than now" without one)
--   얼마에 파세요 - not an upgrade, comparable listings exist on the trade site
--   버리세요      - not an upgrade and no comparable listings
-- Everything is computed with PoB's calculator; prices come from the official
-- trade API through PoB's rate-limited request queue. Nothing is listed or
-- bought automatically.

local dir = ...
dir = dir or ""

local s_format, s_find, s_match, s_gsub = string.format, string.find, string.match, string.gsub
local t_insert, t_sort, t_concat = table.insert, table.sort, table.concat
local m_max, m_min, m_abs, m_floor = math.max, math.min, math.abs, math.floor

local A = {
	auto = true,
	interval = 180,     -- seconds between character refreshes
	lastFetch = 0,
	status = "대기 중",
	results = {},       -- verdict rows, sorted
	byId = {},          -- API item id -> row (prices cached across refreshes)
	seen = {},          -- ids already shown to the user
	newCount = 0,
	queue = nil,        -- coroutine evaluating items
	tradeIds = nil,
}
_G.PoBKoreanAdvisor = A

local function T(s)
	return (_G.PoBKorean and _G.PoBKorean.translate(s)) or s
end

local function loadTradeIds()
	if A.tradeIds then return A.tradeIds end
	local userDir = os.getenv("POB_MAC_USER_DIR")
	local chunk = userDir and loadfile(userDir .. "/ko_data/ko_trade_stats.lua")
	if not chunk then chunk = loadfile(dir .. "data/ko_trade_stats.lua") end
	local ok, data = pcall(chunk or function() return {} end)
	A.tradeIds = (ok and type(data) == "table") and data or {}
	return A.tradeIds
end

-- Old PoB: new("X", args...) ; newer PoB: new("X"):X(args...)
local function make(className, ...)
	local cls = common.classes[className]
	if not cls then
		pcall(LoadModule, "Classes/" .. className)
		cls = common.classes[className]
	end
	if cls and rawget(cls, className) then
		local obj = new(className)
		local r = obj[className](obj, ...)
		return r or obj
	end
	return new(className, ...)
end

-- ---------------------------------------------------------------- items

local rarityNames = { [0] = "NORMAL", [1] = "MAGIC", [2] = "RARE", [3] = "UNIQUE", [9] = "RELIC" }

local function clean(s)
	s = tostring(s or "")
	s = s_gsub(s, "%[([^|%]]+)|([^%]]+)%]", "%2")
	s = s_gsub(s, "%[([^%]]+)%]", "%1")
	return s
end

local function itemFromApi(d)
	local lines = { "Rarity: " .. (rarityNames[d.frameType] or "NORMAL") }
	if d.name and #d.name > 0 then t_insert(lines, clean(d.name)) end
	t_insert(lines, clean(d.typeLine))
	if d.ilvl then t_insert(lines, "Item Level: " .. d.ilvl) end
	for _, p in ipairs(d.properties or {}) do
		if clean(p.name) == "Quality" and p.values and p.values[1] then
			local q = s_match(tostring(p.values[1][1]), "(%d+)")
			if q then t_insert(lines, "Quality: " .. q) end
		end
	end
	local imp = {}
	for _, l in ipairs(d.enchantMods or {}) do t_insert(imp, "{enchant}" .. clean(l)) end
	for _, l in ipairs(d.runeMods or {}) do t_insert(imp, "{rune}" .. clean(l)) end
	for _, l in ipairs(d.implicitMods or {}) do t_insert(imp, clean(l)) end
	t_insert(lines, "Implicits: " .. #imp)
	for _, l in ipairs(imp) do t_insert(lines, l) end
	for _, l in ipairs(d.fracturedMods or {}) do t_insert(lines, "{fractured}" .. clean(l)) end
	for _, l in ipairs(d.explicitMods or {}) do t_insert(lines, clean(l)) end
	for _, l in ipairs(d.desecratedMods or {}) do t_insert(lines, "{desecrated}" .. clean(l)) end
	for _, l in ipairs(d.craftedMods or {}) do t_insert(lines, "{crafted}" .. clean(l)) end
	if d.corrupted then t_insert(lines, "Corrupted") end
	local raw = t_concat(lines, "\n")
	local ok, item = pcall(make, "Item", raw)
	if not ok or not item or not item.base then
		return nil
	end
	if item.BuildModList then pcall(item.BuildModList, item) end
	item.koApiId = d.id
	item.koApi = d
	return item
end

local twoSlot = { Ring = { "Ring 1", "Ring 2" } }
local offhandTypes = { Shield = true, Quiver = true, Focus = true, Buckler = true }

local function candidateSlots(build, item)
	local tab = build.itemsTab
	local slots = {}
	local function try(name)
		local slot = tab.slots[name]
		if slot and (not slot.IsShown or slot:IsShown()) then
			local ok, valid = pcall(tab.IsItemValidForSlot, tab, item, name)
			if not ok or valid then t_insert(slots, name) end
		end
	end
	local t = item.type
	if twoSlot[t] then
		for _, n in ipairs(twoSlot[t]) do try(n) end
	elseif tab.slots[t] then
		try(t)
	elseif offhandTypes[t] then
		try("Weapon 2")
	elseif item.base and item.base.weapon then
		try("Weapon 1")
		if item.base.type and not s_find(item.type or "", "Two Hand") and not s_find(item.type or "", "Bow") then
			try("Weapon 2")
		end
	end
	return slots
end

-- ---------------------------------------------------------------- scoring

local RES = { FireResist = "화염 저항", ColdResist = "냉기 저항", LightningResist = "번개 저항", ChaosResist = "카오스 저항" }

local function num(o, k) return tonumber(o and o[k]) or 0 end

local function dpsKey(o)
	if num(o, "FullDPS") > 0 then return "FullDPS" end
	return "CombinedDPS"
end

local function fmtPct(x) return s_format("%+.0f%%", x * 100) end

-- Returns score, list of reason strings.
local function scoreChange(cur, new, tgt)
	local score, reasons = 0, {}
	local function rel(k, label, w)
		local c, n = num(cur, k), num(new, k)
		if c <= 0 and n <= 0 then return end
		local d = (n - c) / m_max(c, 1)
		local t = tgt and num(tgt, k) or nil
		local s
		if t and t > c then
			s = (n - c) / (t - c)                 -- share of the gap to the target closed
		else
			s = d                                 -- plain relative change
			if t and d > 0 then s = d * 0.5 end   -- already past target: gains count less
		end
		s = m_max(-1.5, m_min(1.5, s))
		score = score + s * w
		if m_abs(d) >= 0.03 then t_insert(reasons, { m_abs(s * w), label .. " " .. fmtPct(d) }) end
	end
	rel(dpsKey(new), "DPS", 3)
	rel("TotalEHP", "실질 피격 한도", 2)
	rel("Life", "생명력", 0.7)
	rel("EnergyShield", "에너지 보호막", 0.7)
	for k, label in pairs(RES) do
		local cap = k == "ChaosResist" and 0.5 or 1
		local c, n = num(cur, k), num(new, k)
		local want = tgt and m_max(num(tgt, k), 0) or 75
		if k ~= "ChaosResist" then want = m_max(want, 75) end
		local before = m_min(c, want)
		local after = m_min(n, want)
		if after ~= before then
			local s = (after - before) / 25 * cap
			score = score + s
			if after > before and n >= want and c < want then
				t_insert(reasons, { m_abs(s), s_format("%s %d%% 달성", label, want) })
			else
				t_insert(reasons, { m_abs(s), s_format("%s %d%%→%d%%", label, c, n) })
			end
		end
	end
	local sc, sn = num(cur, "SpiritUnreserved"), num(new, "SpiritUnreserved")
	if sc >= 0 and sn < 0 then
		score = score - 2
		t_insert(reasons, { 2, "정신력 부족(스킬 예약 불가)" })
	end
	t_sort(reasons, function(a, b) return a[1] > b[1] end)
	local out = {}
	for i = 1, m_min(3, #reasons) do out[i] = reasons[i][2] end
	return score, out
end

-- Share of the target build's mods (for the same slot) the candidate has.
local function modOverlap(item, targetItem)
	if not targetItem or not _G.PoBKorean then return 0, 0 end
	local tok = _G.PoBKorean.tokenize
	local want, have = {}, 0
	local wantCount = 0
	for _, ml in ipairs(targetItem.explicitModLines or {}) do
		local key = tok(ml.line or "")
		if not want[key] then want[key] = true; wantCount = wantCount + 1 end
	end
	if wantCount == 0 then return 0, 0 end
	local hit = {}
	for _, list in ipairs({ item.explicitModLines or {}, item.implicitModLines or {} }) do
		for _, ml in ipairs(list) do
			local key = tok(ml.line or "")
			if want[key] and not hit[key] then hit[key] = true; have = have + 1 end
		end
	end
	return have, wantCount
end

local function targetEntry(build)
	local ct = build.compareTab
	if ct and ct.compareEntries and #ct.compareEntries > 0 then
		local idx = (ct.activeCompareIndex and ct.activeCompareIndex > 0) and ct.activeCompareIndex or 1
		return ct.compareEntries[idx]
	end
end

local function targetOutput(entry)
	if not entry or not entry.calcsTab then return nil end
	return entry.calcsTab.mainOutput
end

local function targetSlotItem(entry, slotName)
	if not entry or not entry.itemsTab then return nil end
	local slot = entry.itemsTab.slots and entry.itemsTab.slots[slotName]
	if slot and slot.selItemId and slot.selItemId ~= 0 then
		return entry.itemsTab.items[slot.selItemId]
	end
end

-- ---------------------------------------------------------------- pricing

local function tradeRequests()
	if not A.trq then
		local ok, r = pcall(make, "TradeQueryRequests")
		if ok then A.trq = r end
	end
	return A.trq
end

local function firstNumber(line)
	local key, toks = _G.PoBKorean.tokenize(line)
	local v = toks[1] and tonumber((toks[1]:gsub("[%+%(%)]", ""):gsub("%-.*", ""):gsub(",", "")))
	return key, v
end

local function buildQuery(item)
	local q = { query = { status = { option = "online" }, stats = { } }, sort = { price = "asc" } }
	if item.rarity == "UNIQUE" or item.rarity == "RELIC" then
		q.query.name = item.title
		q.query.type = item.baseName
		return q
	end
	q.query.type = item.baseName
	local ids = loadTradeIds()
	local filters = {}
	for _, ml in ipairs(item.explicitModLines or {}) do
		local key, v = firstNumber(ml.line or "")
		local spec = ids[key]
		if spec and spec[1] then
			local f = { id = spec[1] }
			if v and v > 0 and not spec[3] then f.value = { min = m_floor(v * 0.85) } end
			t_insert(filters, f)
		end
	end
	if #filters == 0 then return nil end
	q.query.stats[1] = { type = "count", value = { min = m_max(1, #filters - 2) }, filters = filters }
	q.query.filters = { type_filters = { filters = { rarity = { option = "nonunique" } } } }
	return q
end

local SELL_MIN = { divine = 0.1, chaos = 1, exalted = 2, annul = 1, regal = 5 }

-- Trade search -> { amount (median of cheapest), currency, min, count } via cb.
function A.searchPrice(q, league, cb)
	local trq = tradeRequests()
	if not trq or not league then return cb(nil, "시세 조회 불가") end
	trq:SearchWithQuery("poe2", league, require("dkjson").encode(q), function(items, errMsg)
		if errMsg and tostring(errMsg):find("No Matching Results", 1, true) then return cb({ count = 0 }) end
		if errMsg or type(items) ~= "table" then return cb(nil, "시세 조회 실패: " .. tostring(errMsg)) end
		local byCur = {}
		for _, it in ipairs(items) do
			if it.amount and it.currency then
				byCur[it.currency] = byCur[it.currency] or {}
				t_insert(byCur[it.currency], it.amount)
			end
		end
		local best, bestN
		for cur, list in pairs(byCur) do
			if not bestN or #list > bestN then best, bestN = cur, #list end
		end
		if not best then return cb({ count = 0 }) end
		local list = byCur[best]
		t_sort(list)
		cb({ amount = list[m_max(1, m_floor((#list + 1) / 2))], currency = best, min = list[1], count = #items })
	end)
end

-- League for trade searches: last downloaded character, the character
-- picked in the Import tab, or the one remembered from an earlier session.
local leagueFile = os.getenv("POB_MAC_USER_DIR") and (os.getenv("POB_MAC_USER_DIR") .. "/ko_league.txt")
function A.currentLeague()
	local lg = A.lastChar and A.lastChar.league
	if not lg then
		local build = main and main.modes and main.modes.BUILD
		local cs = build and build.importTab and build.importTab.controls and build.importTab.controls.charSelect
		local e = cs and cs.list and cs.list[cs.selIndex or 0]
		lg = e and e.char and e.char.league
		if not lg and build and build.importTab then lg = build.importTab.lastLeague end
	end
	if lg then
		if lg ~= A.savedLeague and leagueFile then
			local f = io.open(leagueFile, "w")
			if f then f:write(lg) f:close() end
			A.savedLeague = lg
		end
		return lg
	end
	if not A.savedLeague and leagueFile then
		local f = io.open(leagueFile, "r")
		if f then A.savedLeague = f:read("*l") f:close() end
	end
	return A.savedLeague
end

-- Normal/magic item: a guide base to keep, or a base worth selling to crafters
local function guideBaseFor(build, item)
	local G = _G.PoBKoreanGuide
	if not G or not G.group or not G.Stage then return nil end
	local stage = G.Stage(build)
	for _, g in ipairs(stage and G.GearAt(stage, tonumber(build.characterLevel) or 1) or {}) do
		if not g.unique and g.base == item.baseName then return g end
	end
end

local function priceBase(row, league)
	if not league then row.baseDone = true return end
	row.basePricing = true
	local q = { query = { status = { option = "online" }, type = row.item.baseName, stats = {},
		filters = { type_filters = { filters = { rarity = { option = "normal" } } },
			misc_filters = { filters = { ilvl = { min = m_max(1, (row.item.itemLevel or 1) - 2) } } } } },
		sort = { price = "asc" } }
	A.searchPrice(q, league, function(res)
		row.basePricing = false
		row.baseDone = true
		if res and res.count and res.count > 0 then
			row.baseAmount, row.baseCurrency = res.amount, res.currency
			row.basePrice = s_format("%s %s (매물 %d개)", tostring(res.amount), (_G.PoBKoreanGuide and _G.PoBKoreanGuide.CurName or T)(res.currency), res.count)
		end
	end)
end

local function priceItem(row, league)
	local trq = tradeRequests()
	if not trq or not league then
		row.price = "시세 조회 불가"
		return
	end
	local q = buildQuery(row.item)
	if not q then
		row.price = nil
		row.priceDone = true
		return
	end
	local json = require("dkjson").encode(q)
	row.pricing = true
	trq:SearchWithQuery("poe2", league, json, function(items, errMsg)
		row.pricing = false
		row.priceDone = true
		if errMsg and tostring(errMsg):find("No Matching Results", 1, true) then
			row.listings = 0
			return
		end
		if errMsg or type(items) ~= "table" then
			row.price = "시세 조회 실패: " .. tostring(errMsg)
			return
		end
		-- cheapest few listings, most common currency
		local byCur = {}
		for _, it in ipairs(items) do
			if it.amount and it.currency then
				byCur[it.currency] = byCur[it.currency] or {}
				t_insert(byCur[it.currency], it.amount)
			end
		end
		local best, bestN
		for cur, list in pairs(byCur) do
			if not bestN or #list > bestN then best, bestN = cur, #list end
		end
		if not best then
			row.listings = 0
			return
		end
		local list = byCur[best]
		t_sort(list)
		local mid = list[m_max(1, m_floor((#list + 1) / 2))]
		row.listings = #items
		row.priceAmount, row.priceCurrency = mid, best
		row.price = s_format("%s %s (최저 %s, 매물 %d개)", tostring(mid), (_G.PoBKoreanGuide and _G.PoBKoreanGuide.CurName or T)(best), tostring(list[1]), #items)
	end)
end

-- ---------------------------------------------------------------- evaluation

-- Bag items. PoE1-style responses use charData.inventory; PoE2 responses can
-- put them elsewhere (e.g. "rucksack" or mixed into "items"), so take every
-- list of items whose inventoryId is a bag and is not equipped.
local BAG_IDS = { MainInventory = true, Rucksack = true, Inventory = true, Backpack = true }
function A.bagItems(charData)
	local out, seen = {}, {}
	local function scan(list, assumeBag)
		if type(list) ~= "table" then return end
		for _, d in ipairs(list) do
			if type(d) == "table" and d.id and not seen[d.id] and (d.typeLine or d.baseType)
				and (assumeBag or BAG_IDS[d.inventoryId or ""]) then
				seen[d.id] = true
				t_insert(out, d)
			end
		end
	end
	scan(charData.inventory, true)
	scan(charData.rucksack, true)
	for k, v in pairs(charData) do
		if k ~= "equipment" and k ~= "jewels" and type(v) == "table" then scan(v, false) end
	end
	return out
end

function A.describeKeys(charData)
	local parts = {}
	for k, v in pairs(charData or {}) do
		if type(v) == "table" then t_insert(parts, s_format("%s:%d", k, #v)) end
	end
	table.sort(parts)
	return t_concat(parts, " ")
end

-- Guide stat priorities for a slot ("# to maximum Life", ...) -> how many
-- of them the item has. Used when no Compare-tab target is set.
local function guidePriorities(build, slotName)
	local G = _G.PoBKoreanGuide
	if not G or not G.group or not G.Stage then return nil end
	local stage = G.Stage(build)
	if not stage then return nil end
	for _, g in ipairs(G.GearAt(stage, tonumber(build.characterLevel) or 1)) do
		if g.slot == slotName then return g.priority, g end
	end
end

local function guideMatch(item, prio)
	if not prio or #prio == 0 then return 0, 0 end
	local lines = {}
	for _, list in ipairs({ item.explicitModLines or {}, item.implicitModLines or {}, item.enchantModLines or {} }) do
		for _, ml in ipairs(list) do t_insert(lines, (ml.line or ""):lower()) end
	end
	local have = 0
	for _, p in ipairs(prio) do
		-- "+#% total Resistance" style pseudo lines: any resistance counts
		local pat = p:lower():gsub("^%+", ""):gsub("total ", ""):gsub("[%(%)%.%%%+%-%*%?%[%]%^%$]", "%%%0"):gsub("#", "[%%d%%.%%-]+")
		for _, l in ipairs(lines) do
			if l:find(pat) or (p:find("total Resistance", 1, true) and l:find("resistance", 1, true)) then have = have + 1 break end
		end
	end
	return have, #prio
end

local function evaluate(build, charData)
	local calcFunc, baseOut = build.calcsTab:GetMiscCalculator()
	local cur = baseOut or build.calcsTab.mainOutput
	local entry = targetEntry(build)
	local tgt = targetOutput(entry)
	local rows = {}
	for _, d in ipairs(A.bagItems(charData)) do
		local row = A.byId[d.id]
		if not row then
			local item = itemFromApi(d)
			if item then
				row = { id = d.id, item = item, name = item.title or item.name or item.baseName }
				A.byId[d.id] = row
			end
		end
		if row then
			local bestScore, bestSlot, bestReasons = -math.huge, nil, nil
			for _, slotName in ipairs(candidateSlots(build, row.item)) do
				local ok, new = pcall(calcFunc, { repSlotName = slotName, repItem = row.item })
				if ok and new then
					local s, reasons = scoreChange(cur, new, tgt)
					local have, want = modOverlap(row.item, targetSlotItem(entry, slotName))
					if want > 0 then
						s = s + (have / want) * 0.8
						if have > 0 then t_insert(reasons, s_format("목표 %s 속성 %d/%d 일치", T(slotName), have, want)) end
					elseif not entry then
						local prio, g = guidePriorities(build, slotName)
						local gh, gw = guideMatch(row.item, prio)
						if gw > 0 then
							s = s + (gh / gw) * 0.6
							if gh > 0 then t_insert(reasons, s_format("가이드 %s 우선 옵션 %d/%d", T(slotName), gh, gw)) end
						end
						if g and g.base ~= "" and row.item.baseName == g.base then
							t_insert(reasons, "가이드 추천 베이스")
							s = s + 0.1
						end
					end
					if s > bestScore then bestScore, bestSlot, bestReasons = s, slotName, reasons end
				end
				coroutine.yield()
			end
			row.score, row.slot, row.reasons = bestScore, bestSlot, bestReasons or {}
			t_insert(rows, row)
		end
	end
	for _, row in ipairs(rows) do
		if row.slot and row.score >= 0.15 then
			row.verdict = "EQUIP"
		elseif row.item.rarity == "NORMAL" or row.item.rarity == "MAGIC" then
			local g = guideBaseFor(build, row.item)
			if g then
				row.verdict = "KEEP_BASE"
				row.baseNote = s_format("가이드 %s 베이스 · 아이템 레벨 %d", T(g.slot), row.item.itemLevel or 0)
			else
				row.verdict = "BASE"
				if not row.baseDone and not row.basePricing then priceBase(row, charData.league) end
			end
		else
			row.verdict = "PRICE"
			if not row.priceDone and not row.pricing then
				priceItem(row, charData.league)
			end
		end
		if not A.seen[row.id] and row.verdict == "EQUIP" then
			A.newCount = A.newCount + 1
		end
	end
	A.results = rows
	A.target = entry and (entry.label or entry.buildName) or nil
	local bag = #A.bagItems(charData)
	A.status = s_format("%s 기준 · 장비 %d개 · 가방 %d개 · 판정 %d개", os.date("%H:%M"), #(charData.equipment or {}), bag, #rows)
	if bag == 0 then
		-- show what the server sent, to see where the bag went
		A.status = A.status .. "  ^8[" .. A.describeKeys(charData) .. "]"
		ConPrintf("[ko advisor] character keys: %s", A.describeKeys(charData))
	end
end

local function finalVerdict(row)
	if row.verdict == "BASE" then
		if row.basePricing or not row.baseDone then return "PRICING" end
		local min = row.baseCurrency and SELL_MIN[row.baseCurrency]
		if row.baseAmount and (not min or row.baseAmount >= min) then return "SELL_BASE" end
		return "TRASH"
	end
	if row.verdict == "PRICE" then
		if row.pricing or not row.priceDone then return "PRICING" end
		local min = row.priceCurrency and SELL_MIN[row.priceCurrency]
		if row.priceAmount and (not min or row.priceAmount >= min) then return "SELL" end
		return "TRASH"
	end
	return row.verdict
end

local function refresh()
	local build = main and main.modes and main.modes.BUILD
	if not build or not build.importTab or not build.calcsTab then
		A.status = "빌드를 먼저 여세요"
		return
	end
	local imp = build.importTab
	local cs = imp.controls and imp.controls.charSelect
	if not cs or not cs.list or not cs.list[cs.selIndex or 0] then
		-- after a restart the list is empty: fetch it (PoB re-selects the
		-- last imported character) and refresh once it arrives
		if imp.DownloadCharacterList and not A.listRequested then
			A.listRequested = os.time()
			A.pendingRefresh = true
			pcall(imp.DownloadCharacterList, imp)
			A.status = "캐릭터 목록 불러오는 중..."
		else
			A.status = "빌드 가져오기 탭에서 캐릭터를 한 번 선택하세요"
		end
		return
	end
	A.pendingRefresh = nil
	A.lastFetch = os.time()
	A.status = "캐릭터 불러오는 중..."
	imp:DownloadCharacter(function(charData)
		if type(charData) ~= "table" then
			A.status = "캐릭터를 불러오지 못했어요"
			return
		end
		A.lastChar = charData
		pcall(A.currentLeague)
		if charData.level and build.characterLevel ~= charData.level and build.characterLevelAutoMode == false then
			-- keep PoB's level in sync so the coach notices level-ups
			build.characterLevel = charData.level
		end
		A.queue = coroutine.create(function() evaluate(build, charData) end)
	end)
end

-- ---------------------------------------------------------------- UI

local verdictStyle = {
	EQUIP = { "^x33FF77", "잠깐 끼세요" },
	SELL = { "^xFFD700", "파세요" },
	TRASH = { "^x999999", "버리세요" },
	KEEP_BASE = { "^x70C0FF", "제작용으로 모으세요" },
	SELL_BASE = { "^xFFD700", "제작 재료로 파세요" },
	PRICING = { "^x8888FF", "시세 확인 중" },
}

local function rowText(row)
	local v = finalVerdict(row)
	local st = verdictStyle[v] or verdictStyle.TRASH
	local head = s_format("%s[%s]^7 %s", st[1], st[2], T(row.name or "?"))
	local detail
	if v == "EQUIP" then
		detail = s_format("%s 자리 · %s", T(row.slot), t_concat(row.reasons, ", "))
	elseif v == "SELL" then
		detail = "권장가 " .. (row.price or "?")
	elseif v == "KEEP_BASE" then
		detail = (row.baseNote or "") .. " · 가이드 창 '목표 템 수치'에서 만드는 법 확인"
	elseif v == "SELL_BASE" then
		detail = "흰 베이스 시세 " .. (row.basePrice or "?")
	elseif v == "PRICING" then
		detail = "거래소 검색 중..."
	else
		detail = row.listings == 0 and "비슷한 매물 없음" or (row.price and ("시세 " .. row.price) or "업그레이드 아님")
	end
	return head, detail
end

local order = { EQUIP = 1, SELL = 2, SELL_BASE = 3, KEEP_BASE = 4, PRICING = 5, TRASH = 6 }

function A.OpenPopup()
	A.newCount = 0
	for _, row in ipairs(A.results) do A.seen[row.id] = true end
	local rows = {}
	for _, row in ipairs(A.results) do t_insert(rows, row) end
	t_sort(rows, function(a, b)
		local va, vb = order[finalVerdict(a)] or 9, order[finalVerdict(b)] or 9
		if va ~= vb then return va < vb end
		return (a.score or 0) > (b.score or 0)
	end)
	local controls = {}
	local y = 20
	local G = _G.PoBKoreanGuide
	local header = A.target and ("목표 빌드: " .. A.target)
		or (G and G.group and ("목표: 가이드 장비 우선순위 (" .. tostring(G.group.name) .. ")"))
		or "목표 빌드 없음 (비교 탭에 넣거나 가이드를 불러오면 그 기준으로 판정해요)"
	t_insert(controls, make("LabelControl", nil, { 0, y, 0, 16 }, "^7" .. header))
	y = y + 18
	t_insert(controls, make("LabelControl", nil, { 0, y, 0, 14 }, "^8" .. A.status))
	y = y + 24
	local shown = 0
	for _, row in ipairs(rows) do
		if shown >= 14 then break end
		local head, detail = rowText(row)
		t_insert(controls, make("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, head))
		t_insert(controls, make("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 40, y + 17, 0, 14 }, "^7" .. detail))
		y = y + 38
		shown = shown + 1
	end
	if shown == 0 then
		t_insert(controls, make("LabelControl", nil, { 0, y, 0, 16 }, "^7가방에 판정할 아이템이 없어요"))
		y = y + 24
	end
	y = y + 10
	controls.refresh = make("ButtonControl", nil, { -150, y, 120, 20 }, "지금 갱신", function()
		main:ClosePopup()
		refresh()
	end)
	controls.auto = make("ButtonControl", nil, { 0, y, 150, 20 }, function()
		return A.auto and "자동 갱신: 켜짐" or "자동 갱신: 꺼짐"
	end, function()
		A.auto = not A.auto
	end)
	controls.close = make("ButtonControl", nil, { 150, y, 100, 20 }, "닫기", function()
		main:ClosePopup()
	end)
	main:OpenPopup(760, y + 34, "템 매니저", controls, nil, nil, "close")
end

local function ensureButton(build)
	local c = build.controls
	if not c or c.koAdvisor or not c.modeCompare then return end
	c.koAdvisor = make("ButtonControl", { "LEFT", c.modeCompare, "RIGHT" }, { 4, 0, 72, 20 }, function()
		if A.newCount > 0 then return s_format("^x33FF77추천 %d", A.newCount) end
		return "추천"
	end, function()
		A.OpenPopup()
	end)
	c.koCoach = make("ButtonControl", { "LEFT", c.koAdvisor, "RIGHT" }, { 4, 0, 72, 20 }, function()
		local C = _G.PoBKoreanCoach
		if C and C.running then return "^x8888FF코치..." end
		local G = _G.PoBKoreanGuide
		local n = G and G.todoCount or 0
		return n > 0 and s_format("^x33FF77가이드 ●%d", n) or "가이드"
	end, function()
		if _G.PoBKoreanGuide then
			_G.PoBKoreanGuide.OpenPopup()
		elseif _G.PoBKoreanCoach then
			_G.PoBKoreanCoach.OpenDashboard()
		end
	end)
end

-- Per-frame tick: add the button, step the evaluation, auto refresh.
local function tick()
	local build = main and main.modes and main.modes.BUILD
	if build and build.controls then
		pcall(ensureButton, build)
	end
	if A.trq then pcall(A.trq.ProcessQueue, A.trq) end
	if A.pendingRefresh and build and build.importTab then
		local cs = build.importTab.controls and build.importTab.controls.charSelect
		if cs and cs.list and cs.list[cs.selIndex or 0] then
			A.pendingRefresh = nil
			pcall(refresh)
		elseif A.listRequested and os.time() - A.listRequested > 30 then
			A.pendingRefresh = nil
			A.listRequested = nil
			A.status = "캐릭터 목록을 못 받았어요. 빌드 가져오기 탭에서 로그인 상태를 확인하세요"
		end
	end
	if _G.PoBKoreanCoach then pcall(_G.PoBKoreanCoach.Tick) end
	if _G.PoBKoreanGuide then pcall(_G.PoBKoreanGuide.Tick) end
	if A.queue then
		local ok, err = coroutine.resume(A.queue)
		if not ok then
			A.status = "판정 중 오류: " .. tostring(err)
			A.queue = nil
		elseif coroutine.status(A.queue) == "dead" then
			A.queue = nil
		end
	elseif A.auto and build and os.time() - A.lastFetch > A.interval then
		local imp = build.importTab
		local cs = imp and imp.controls and imp.controls.charSelect
		if cs and cs.list and cs.list[cs.selIndex or 0] and main.api and main.api.authToken then
			pcall(refresh)
		else
			A.lastFetch = os.time() -- check again later
		end
	end
end

A.tick = tick
A.refresh = refresh
A.evaluate = evaluate
A.itemFromApi = itemFromApi
A.scoreChange = scoreChange
A.buildQuery = buildQuery
A.finalVerdict = finalVerdict
A.candidateSlots = candidateSlots

-- main.onFrameFuncs exists once Main has initialised; hook lazily.
function A.install()
	if A.installed or type(main) ~= "table" or type(main.onFrameFuncs) ~= "table" then return false end
	main.onFrameFuncs["KoreanAdvisor"] = function()
		local ok, err = pcall(tick)
		if not ok then A.status = "오류: " .. tostring(err) end
	end
	A.installed = true
	return true
end

return A

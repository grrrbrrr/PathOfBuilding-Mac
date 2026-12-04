-- AI build coach ("육성 코치") for Path of Building PoE2, Korean edition.
--
-- Sends a compact summary of the current character (from PoB: class,
-- ascendancy, level, skills and supports, key stats, equipped items,
-- allocated notables), the Compare-tab target build and the item advisor's
-- inventory verdicts to the Claude API, with web search enabled so Claude can
-- check the current league meta, guides and prices. Shows the advice in a
-- paged popup. Monthly spend is tracked locally and capped.

local dir = ...
local s_format, s_find, s_match, s_gsub, s_sub = string.format, string.find, string.match, string.gsub, string.sub
local t_insert, t_concat = table.insert, table.concat
local m_max, m_min, m_floor = math.max, math.min, math.floor

local C = {
	model = "claude-sonnet-5-5",
	fallbackModel = "claude-haiku-5-5",
	budget = 100,          -- USD per calendar month
	auto = true,
	minInterval = 20 * 60, -- seconds between automatic runs
	autoInterval = 2 * 3600,
	lastRun = 0,
	lastLevel = nil,
	running = false,
	status = "",
	text = nil,
	page = 1,
}
_G.PoBKoreanCoach = C

-- USD per million tokens; web search USD per search.
local PRICES = {
	["claude-sonnet-5-5"] = { 2, 10 },
	["claude-opus-5-5"] = { 4, 20 },
	["claude-haiku-5-5"] = { 0.10, 0.50 },
}
local SEARCH_PRICE = 0.01

local userDir = os.getenv("POB_MAC_USER_DIR")
local function path(name) return userDir and (userDir .. "/" .. name) or nil end

local function readFile(name)
	local p = path(name)
	local f = p and io.open(p, "r")
	if not f then return nil end
	local s = f:read("*a")
	f:close()
	return s
end

local function writeFile(name, text)
	local p = path(name)
	local f = p and io.open(p, "w")
	if f then f:write(text) f:close() end
end

-- ---------------------------------------------------------------- key, budget

function C.GetKey()
	local k = readFile("ko_coach_key")
	k = k and k:match("^%s*(.-)%s*$")
	return (k and #k > 20) and k or nil
end

function C.SetKey(k)
	writeFile("ko_coach_key", (k or ""):match("^%s*(.-)%s*$"))
end

local function month() return os.date("%Y-%m") end

function C.Spent()
	local s = readFile("ko_coach_usage") or ""
	local m, v = s:match("^(%d+%-%d+)%s+([%d%.]+)")
	if m == month() then return tonumber(v) or 0 end
	return 0
end

local function addSpend(usd)
	writeFile("ko_coach_usage", s_format("%s %.4f\n", month(), C.Spent() + usd))
end

local function costOf(model, usage)
	local p = PRICES[model] or PRICES["claude-sonnet-5-5"]
	local inTok = (usage.input_tokens or 0) + (usage.cache_creation_input_tokens or 0) * 1.25 + (usage.cache_read_input_tokens or 0) * 0.1
	local outTok = usage.output_tokens or 0
	local searches = usage.server_tool_use and usage.server_tool_use.web_search_requests or 0
	return inTok / 1e6 * p[1] + outTok / 1e6 * p[2] + searches * SEARCH_PRICE
end

-- ---------------------------------------------------------------- context

local function num(o, k) return tonumber(o and o[k]) or 0 end

local function itemSummary(item)
	if not item then return nil end
	local lines = { (item.title or item.name or "?") .. " [" .. tostring(item.baseName or item.type or "") .. "]" }
	local n = 0
	for _, list in ipairs({ item.implicitModLines or {}, item.explicitModLines or {} }) do
		for _, ml in ipairs(list) do
			if n < 8 and ml.line then t_insert(lines, "  " .. ml.line) n = n + 1 end
		end
	end
	return t_concat(lines, "\n")
end

local function buildSummary(b, label)
	if not b then return "" end
	local out = {}
	local spec = b.spec
	local cls = spec and spec.curClassName or "?"
	local asc = spec and spec.curAscendClassName or "None"
	t_insert(out, s_format("[%s] class=%s ascendancy=%s level=%s", label, tostring(cls), tostring(asc), tostring(b.characterLevel)))
	local o = b.calcsTab and b.calcsTab.mainOutput
	if o then
		t_insert(out, s_format("stats: DPS=%.0f Life=%d ES=%d Mana=%d SpiritUnreserved=%d EHP=%.0f Armour=%d Evasion=%d Res(F/C/L/Ch)=%d/%d/%d/%d MoveSpeed=%.2f",
			m_max(num(o, "FullDPS"), num(o, "CombinedDPS")), num(o, "Life"), num(o, "EnergyShield"), num(o, "Mana"), num(o, "SpiritUnreserved"),
			num(o, "TotalEHP"), num(o, "Armour"), num(o, "Evasion"),
			num(o, "FireResist"), num(o, "ColdResist"), num(o, "LightningResist"), num(o, "ChaosResist"), num(o, "EffectiveMovementSpeedMod")))
	end
	if b.skillsTab and b.skillsTab.socketGroupList then
		t_insert(out, "skills:")
		for i, g in ipairs(b.skillsTab.socketGroupList) do
			if i > 12 then break end
			local gems = {}
			for _, gem in ipairs(g.gemList or {}) do
				t_insert(gems, s_format("%s(%s)", tostring(gem.nameSpec or (gem.grantedEffect and gem.grantedEffect.name) or "?"), tostring(gem.level or "")))
			end
			t_insert(out, "  - " .. t_concat(gems, " + ") .. ((i == b.mainSocketGroup) and "  <- main" or ""))
		end
	end
	if spec and spec.allocNodes then
		local notables = {}
		for _, node in pairs(spec.allocNodes) do
			if node.isNotable or node.isKeystone or node.ascendancyName then t_insert(notables, node.dn) end
		end
		table.sort(notables)
		local used = 0
		for _ in pairs(spec.allocNodes) do used = used + 1 end
		t_insert(out, s_format("passives allocated=%d; notables/keystones/ascendancy: %s", used, t_concat(notables, ", ")))
	end
	if b.itemsTab and b.itemsTab.slots then
		t_insert(out, "equipped:")
		local names = {}
		for name in pairs(b.itemsTab.slots) do t_insert(names, name) end
		table.sort(names)
		for _, name in ipairs(names) do
			local slot = b.itemsTab.slots[name]
			if slot.selItemId and slot.selItemId ~= 0 and not slot.nodeId then
				local s = itemSummary(b.itemsTab.items[slot.selItemId])
				if s then t_insert(out, "  " .. name .. ": " .. s) end
			end
		end
	end
	return t_concat(out, "\n")
end

local function gatherContext(build)
	local parts = {}
	t_insert(parts, buildSummary(build, "CURRENT CHARACTER"))
	local adv = _G.PoBKoreanAdvisor
	local ct = build.compareTab
	if ct and ct.compareEntries and #ct.compareEntries > 0 then
		local e = ct.compareEntries[(ct.activeCompareIndex or 0) > 0 and ct.activeCompareIndex or 1]
		t_insert(parts, buildSummary(e, "TARGET BUILD (" .. tostring(e.label or e.buildName) .. ")"))
	else
		t_insert(parts, "[TARGET BUILD] none set in the Compare tab")
	end
	if adv and adv.results and #adv.results > 0 then
		local inv = { "[INVENTORY VERDICTS from PoB calculations]" }
		for i, row in ipairs(adv.results) do
			if i > 25 then break end
			local v = adv.finalVerdict and adv.finalVerdict(row) or "?"
			t_insert(inv, s_format("  %s | %s | slot=%s | %s | price=%s", tostring(row.name), v, tostring(row.slot), t_concat(row.reasons or {}, "; "), tostring(row.price)))
		end
		t_insert(parts, t_concat(inv, "\n"))
	end
	local league = adv and adv.lastChar and adv.lastChar.league
	t_insert(parts, "[LEAGUE] " .. tostring(league or "unknown") .. " ; platform: Xbox with cross-play (PC trade site)")
	return t_concat(parts, "\n\n")
end

local SYSTEM = [[너는 Path of Exile 2 전문 육성 코치다. 사용자는 엑스박스(크로스플레이)로 한국어 클라이언트를 쓴다.
사용자의 현재 캐릭터, 목표 빌드, 가방 템 판정(PoB 계산 결과)을 받는다.
반드시 web_search로 현재 리그의 메타(poe.ninja 빌드 통계), 해당 빌드/스킬의 최신 가이드(maxroll, mobalytics 등), 주요 템·재료 시세를 확인한 뒤 답하라. 기억에만 의존해 수치나 시세를 지어내지 마라. 확인 못 한 것은 "확인 필요"라고 적어라.
게임 용어는 한국어 클라이언트 공식 용어를 쓰고, 처음 나올 때만 영어 원문을 괄호로 붙여라.
아래 형식 그대로, 전체 1000단어 이내, 각 항목은 짧은 불릿으로 답하라:

## 지금 할 일
(가장 중요한 3가지, 순서대로)
## 패시브
(다음에 찍을 노드를 순서대로, "여기까지 찍고 멈추세요" 지점 포함)
## 스킬·보조 젬
(메인 스킬별로 초반/중반/후반 보조 젬 조합, 지금 살 젬)
## 장비
(사세요: 템·예상 가격 / 잠깐 끼세요 / 모으세요 / 파세요 / 버리세요)
## 파밍
(어디서 무엇을 목표로 사냥, 그에 맞는 세팅, 경로석 등급, 아틀라스 패시브, 서판 운용)
## 돈 벌기
(지금 캐릭터로 가능한 수익 루트와 예상 수익)
]]

-- ---------------------------------------------------------------- API call

local SEARCH_TOOL_TYPES = { "web_search_20260209", "web_search_20250305" }
C.toolIdx = 1

local function requestBody(model, context)
	local dkjson = require("dkjson")
	return dkjson.encode({
		model = model,
		max_tokens = 4000,
		system = SYSTEM,
		tools = { { type = SEARCH_TOOL_TYPES[C.toolIdx], name = "web_search", max_uses = 6 } },
		messages = { { role = "user", content = "다음은 PoB에서 뽑은 내 캐릭터 정보야. 육성 코칭해줘.\n\n" .. context } },
	})
end

local function extractText(resp)
	local out = {}
	for _, block in ipairs(resp.content or {}) do
		if block.type == "text" and block.text then t_insert(out, block.text) end
	end
	return t_concat(out, "")
end

function C.Run(reason)
	if C.running then return end
	local key = C.GetKey()
	if not key then
		C.status = "AI 키가 없어요. '키 설정'에서 넣어주세요."
		return
	end
	local spent = C.Spent()
	if spent >= C.budget then
		C.status = s_format("이번 달 예산 $%.0f를 다 썼어요 (%s). 다음 달에 다시 켜져요.", C.budget, month())
		return
	end
	local build = main and main.modes and main.modes.BUILD
	if not build or not build.calcsTab then
		C.status = "빌드를 먼저 여세요"
		return
	end
	local model = spent >= C.budget * 0.8 and C.fallbackModel or C.model
	local ok, context = pcall(gatherContext, build)
	if not ok then
		C.status = "캐릭터 정보 정리 실패: " .. tostring(context)
		return
	end
	C.running = true
	C.lastRun = os.time()
	C.status = "AI 코치가 메타·가이드를 확인하는 중... (1~2분)"
	local header = t_concat({
		"x-api-key: " .. key,
		"anthropic-version: 2023-06-01",
		"content-type: application/json",
	}, "\n")
	launch:DownloadPage("https://api.anthropic.com/v1/messages", function(response, errMsg)
		C.running = false
		local body = response and response.body
		local resp = body and require("dkjson").decode(body)
		if type(resp) == "table" and resp.usage then
			addSpend(costOf(model, resp.usage))
		end
		if errMsg or type(resp) ~= "table" or resp.type == "error" then
			local msg = type(resp) == "table" and resp.error and resp.error.message or errMsg or "응답 없음"
			-- older API versions only know the earlier web search tool type
			if s_find(tostring(msg), "web_search", 1, true) and C.toolIdx < #SEARCH_TOOL_TYPES then
				C.toolIdx = C.toolIdx + 1
				return C.Run(reason)
			end
			if s_find(tostring(msg), "authentication") or s_find(tostring(errMsg), "401") then
				msg = "키가 올바르지 않아요 (" .. tostring(msg) .. ")"
			end
			C.status = "AI 호출 실패: " .. tostring(msg)
			return
		end
		C.text = extractText(resp)
		C.page = 1
		C.updated = os.date("%m/%d %H:%M")
		C.status = s_format("%s 갱신 (%s) · 이번 달 $%.2f / $%.0f", C.updated, reason or "수동", C.Spent(), C.budget)
		writeFile("ko_coach_last.txt", C.updated .. "\n" .. C.text)
	end, { header = header, body = requestBody(model, context) })
end

-- ---------------------------------------------------------------- UI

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

local WIDTH = 820
local LINES_PER_PAGE = 30

local function wrap(text)
	local out = {}
	for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
		local line = raw:gsub("%*%*", "")
		local style = "^7"
		if line:match("^##") then style = "^xFFD700"; line = line:gsub("^#+%s*", "") end
		if line == "" then
			t_insert(out, "")
		else
			-- greedy wrap by measured width (UTF-8 safe: split on spaces)
			local cur = ""
			for word in line:gmatch("%S+") do
				local try = cur == "" and word or (cur .. " " .. word)
				if DrawStringWidth(16, "VAR", try) > WIDTH - 60 and cur ~= "" then
					t_insert(out, style .. cur)
					cur = "  " .. word
				else
					cur = try
				end
			end
			t_insert(out, style .. cur)
		end
	end
	return out
end

function C.OpenKeyPopup()
	local mk = getMake()
	local controls = {}
	t_insert(controls, mk("LabelControl", nil, { 0, 20, 0, 16 }, "^7Claude API 키를 붙여넣으세요 (이 맥에만 저장돼요)"))
	controls.edit = mk("EditControl", nil, { 0, 44, 520, 20 }, "", "sk-ant-...", "%c", 300)
	if controls.edit.SetProtected then controls.edit:SetProtected(true) end
	controls.save = mk("ButtonControl", nil, { -60, 76, 100, 20 }, "저장", function()
		C.SetKey(controls.edit.buf)
		main:ClosePopup()
		C.status = C.GetKey() and "키 저장됨. '지금 코칭'을 눌러보세요." or "키 형식이 이상해요"
	end)
	controls.close = mk("ButtonControl", nil, { 60, 76, 100, 20 }, "취소", function() main:ClosePopup() end)
	main:OpenPopup(560, 110, "AI 키 설정", controls, "save", "edit", "close")
end

function C.OpenPopup()
	local mk = getMake()
	if not C.text then
		local last = readFile("ko_coach_last.txt")
		if last then
			C.updated, C.text = last:match("^([^\n]*)\n(.*)$")
		end
	end
	local lines = C.text and wrap(C.text) or { "^7아직 코칭 결과가 없어요. '지금 코칭'을 눌러주세요." }
	local pages = m_max(1, math.ceil(#lines / LINES_PER_PAGE))
	C.page = m_min(m_max(C.page or 1, 1), pages)
	local controls = {}
	local y = 16
	t_insert(controls, mk("LabelControl", nil, { 0, y, 0, 14 }, function()
		return "^8" .. (C.status ~= "" and C.status or s_format("이번 달 $%.2f / $%.0f", C.Spent(), C.budget))
	end))
	y = y + 22
	local first = (C.page - 1) * LINES_PER_PAGE + 1
	for i = first, m_min(#lines, first + LINES_PER_PAGE - 1) do
		t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, lines[i]))
		y = y + 18
	end
	y = y + 12
	local function reopen() main:ClosePopup() C.OpenPopup() end
	controls.prev = mk("ButtonControl", nil, { -330, y, 70, 20 }, "◀ 이전", function() C.page = C.page - 1 reopen() end)
	controls.prev.enabled = function() return C.page > 1 end
	controls.next = mk("ButtonControl", nil, { -250, y, 70, 20 }, "다음 ▶", function() C.page = C.page + 1 reopen() end)
	controls.next.enabled = function() return C.page < pages end
	controls.run = mk("ButtonControl", nil, { -130, y, 110, 20 }, function()
		return C.running and "코칭 중..." or "지금 코칭"
	end, function() C.Run("수동") end)
	controls.auto = mk("ButtonControl", nil, { 0, y, 130, 20 }, function()
		return C.auto and "자동 코칭: 켜짐" or "자동 코칭: 꺼짐"
	end, function() C.auto = not C.auto end)
	controls.key = mk("ButtonControl", nil, { 120, y, 90, 20 }, "키 설정", function() main:ClosePopup() C.OpenKeyPopup() end)
	controls.close = mk("ButtonControl", nil, { 230, y, 90, 20 }, "닫기", function() main:ClosePopup() end)
	main:OpenPopup(WIDTH, y + 34, s_format("육성 코치  (%d/%d)", C.page, pages), controls, nil, nil, "close")
end

-- Automatic runs: on level-up (rate limited) and every couple of hours.
function C.Tick()
	if not C.auto or C.running or not C.GetKey() then return end
	local build = main and main.modes and main.modes.BUILD
	if not build then return end
	local now = os.time()
	local spent = C.Spent()
	if spent >= C.budget then return end
	local minGap = spent >= C.budget * 0.8 and 6 * 3600 or C.minInterval
	if now - C.lastRun < minGap then return end
	local lvl = build.characterLevel
	if C.lastLevel and lvl ~= C.lastLevel then
		C.lastLevel = lvl
		C.Run("레벨 " .. tostring(lvl))
	elseif now - C.lastRun >= C.autoInterval and C.lastRun > 0 then
		C.Run("정기")
	end
	C.lastLevel = lvl
end

return C

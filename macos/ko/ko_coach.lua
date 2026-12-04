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

function C.GetGuide()
	local g = readFile("ko_coach_guide")
	g = g and g:match("^%s*(.-)%s*$")
	return (g and #g > 0) and g or nil
end

function C.SetGuide(url)
	writeFile("ko_coach_guide", (url or ""):match("^%s*(.-)%s*$"))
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
	local G = _G.PoBKoreanGuide
	local gtext = G and G.group and G.ContextText and G.ContextText(build)
	if gtext then t_insert(parts, gtext) end
	local guide = C.GetGuide()
	if guide and not gtext then
		t_insert(parts, "[GUIDE] 사용자가 따라가는 가이드: " .. guide .. "\n이 가이드의 단계(레벨링/초반 맵핑/후반)와 추천을 최우선 기준으로 삼고, web_search로 내용을 확인하라. 가이드와 현재 메타가 다르면 둘 다 짧게 언급하라.")
	end
	local league = adv and adv.lastChar and adv.lastChar.league
	t_insert(parts, "[LEAGUE] " .. tostring(league or "unknown") .. " ; platform: Xbox with cross-play (PC trade site)")
	return t_concat(parts, "\n\n")
end

local SYSTEM = [[너는 Path of Exile 2 전문 육성 코치다. 사용자는 엑스박스(크로스플레이)로 한국어 클라이언트를 쓴다.
사용자의 현재 캐릭터, 목표 빌드, 가방 템 판정(PoB 계산 결과)을 받는다.
반드시 web_search로 현재 리그 메타(poe.ninja 빌드 통계), 해당 빌드/스킬의 최신 가이드(maxroll, mobalytics 등), 주요 템·재료 시세를 확인한 뒤 답하라. 수치나 시세를 지어내지 말고, 확인 못 한 값은 "확인 필요"라고 적어라.
결과는 PoB 화면에 그림으로 표시된다. 아래 JSON 하나만 출력하라 (설명 문장, 코드 펜스 없이).
- 노드·스킬·젬·아이템 이름 필드(node, skill, supports, item)는 게임의 영어 원문 이름을 정확히 쓴다 (PoB가 찾아서 한국어로 표시한다).
- 나머지 설명 필드는 한국어 클라이언트 공식 용어로 짧게 쓴다.
{
 "todo": ["지금 할 일 1", "2", "3"],
 "passives": {"next": [{"node": "English node name", "why": "짧은 이유"}], "stop": "여기까지 찍고 멈출 지점 설명"},
 "skills": [{"skill": "English active gem name", "role": "주력/이동/버프 등",
             "early": ["English support"], "mid": ["..."], "late": ["..."], "note": "짧게"}],
 "buy": [{"item": "English item or base name", "price": "예: 엑잘 5", "why": "짧게"}],
 "equip": [{"item": "가방 템 이름", "slot": "슬롯", "why": "짧게"}],
 "collect": ["지금 모아둘 템/재료"], "sell": ["팔 것: 가격"], "trash": ["버릴 것"],
 "farming": {"where": "", "target": "", "setup": "", "waystone": "", "atlas": "", "tablets": ""},
 "money": ["수익 루트: 예상 수익"]
}
passives.next 는 지금 바로 찍을 순서대로 최대 15개, 이미 찍은 노드는 제외한다.
[GUIDE FILE] 정보가 있으면 패시브 순서는 PoB가 가이드에서 직접 보여주므로 passives.next 는 빈 배열로 두고 passives.stop 만 한 줄로 쓴다.
모든 설명은 짧게(항목당 한 줄). 전체 응답이 길어지지 않게 한다.]]

-- ---------------------------------------------------------------- API call

local SEARCH_TOOL_TYPES = { "web_search_20260209", "web_search_20250305" }
C.toolIdx = 1

local function requestBody(model, context)
	local dkjson = require("dkjson")
	return dkjson.encode({
		model = model,
		max_tokens = 8000,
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
		C.plan = C.ParsePlan(C.text)
		if C.plan then
			writeFile("ko_coach_plan.json", require("dkjson").encode(C.plan))
			C.ApplyAsSets()
		end
		C.page = 1
		C.updated = os.date("%m/%d %H:%M")
		C.status = s_format("%s 갱신 (%s) · 이번 달 $%.2f / $%.0f%s", C.updated, reason or "수동", C.Spent(), C.budget,
			(C.plan and C.plan._partial) and " · 응답이 길어서 일부만 표시" or (not C.plan and " · 응답을 읽지 못했어요('원문'에서 확인)" or ""))
		writeFile("ko_coach_last.txt", C.updated .. "\n" .. C.text)
		-- the coach window that was open while waiting shows the result now
		local top = main and main.popups and main.popups[1]
		if top and type(top.title) == "string" and top.title:find("육성 코치", 1, true) then
			main:ClosePopup()
			pcall(C.OpenDashboard)
		end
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

function C.OpenGuideUrlPopup()
	local mk = getMake()
	local controls = {}
	t_insert(controls, mk("LabelControl", nil, { 0, 20, 0, 16 }, "^7따라가는 가이드 주소 (maxroll, mobalytics 등)"))
	controls.edit = mk("EditControl", nil, { 0, 44, 620, 20 }, C.GetGuide() or "", "https://...", "%c", 500)
	t_insert(controls, mk("LabelControl", nil, { 0, 72, 0, 14 }, "^8가이드의 PoB 코드는 '비교' 탭에 가져오면 목표 빌드로 쓰여요"))
	controls.save = mk("ButtonControl", nil, { -60, 98, 100, 20 }, "저장", function()
		C.SetGuide(controls.edit.buf)
		main:ClosePopup()
		C.status = C.GetGuide() and "가이드 저장됨. '다시 코칭'을 눌러보세요." or "가이드 지움"
	end)
	controls.close = mk("ButtonControl", nil, { 60, 98, 100, 20 }, "취소", function() main:ClosePopup() end)
	main:OpenPopup(660, 132, "가이드 설정", controls, "save", "edit", "close")
end

function C.OpenGuidePopup()
	if _G.PoBKoreanGuide then return _G.PoBKoreanGuide.OpenPopup() end
	return C.OpenGuideUrlPopup()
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
	controls.guide = mk("ButtonControl", nil, { 220, y, 90, 20 }, "가이드", function() main:ClosePopup() C.OpenGuidePopup() end)
	controls.close = mk("ButtonControl", nil, { 320, y, 90, 20 }, "닫기", function() main:ClosePopup() end)
	main:OpenPopup(WIDTH, y + 34, s_format("육성 코치  (%d/%d)", C.page, pages), controls, nil, nil, "close")
end

-- ---------------------------------------------------------------- visual plan

-- Close a JSON text that was cut off (max_tokens): drop the unfinished tail
-- back to the last complete value and close the open brackets.
local function repairJson(js)
	local stack, inStr, esc = {}, false, false
	local lastGood, lastStack = nil, nil
	for i = 1, #js do
		local ch = js:sub(i, i)
		if inStr then
			if esc then esc = false
			elseif ch == "\\" then esc = true
			elseif ch == '"' then inStr = false end
		else
			if ch == '"' then inStr = true
			elseif ch == "{" or ch == "[" then t_insert(stack, ch)
			elseif ch == "}" or ch == "]" then
				table.remove(stack)
				lastGood, lastStack = i, { unpack(stack) }
				if #stack == 0 then return js:sub(1, i) end
			elseif ch == "," then
				lastGood, lastStack = i - 1, { unpack(stack) }
			end
		end
	end
	if not lastGood then return nil end
	local out = js:sub(1, lastGood)
	for k = #lastStack, 1, -1 do out = out .. (lastStack[k] == "{" and "}" or "]") end
	return out
end

function C.ParsePlan(text)
	if type(text) ~= "string" then return nil end
	local dk = require("dkjson")
	local start = text:find("{", 1, true)
	if not start then return nil end
	-- the balanced object must start at the first brace (a cut-off reply
	-- would otherwise match an inner object)
	local js = text:match("^%b{}", start)
	local plan = js and dk.decode(js)
	if type(plan) ~= "table" then
		local fixed = start and repairJson(text:sub(start))
		plan = fixed and dk.decode(fixed)
		if type(plan) == "table" then plan._partial = true end
	end
	return type(plan) == "table" and plan or nil
end

local function T(s) return (_G.PoBKorean and _G.PoBKorean.translate(s)) or s end

-- English or Korean node name -> node ids in the current tree (unallocated first)
local function findNodes(spec, name)
	if not spec or type(name) ~= "string" then return {} end
	local want = name:lower():gsub("^%s+", ""):gsub("%s+$", "")
	local hits = {}
	for id, node in pairs(spec.nodes) do
		local dn = node.dn and node.dn:lower()
		if dn and (dn == want or (T(node.dn) or ""):lower() == want) then
			t_insert(hits, node)
		end
	end
	table.sort(hits, function(a, b)
		if (a.alloc and 1 or 0) ~= (b.alloc and 1 or 0) then return not a.alloc end
		return (a.pathDist or 999) < (b.pathDist or 999)
	end)
	return hits
end

-- Ordered recommended nodes: { node, order, why }
function C.PlanNodes(build)
	local out = {}
	local plan = C.plan
	if not plan or not plan.passives or type(plan.passives.next) ~= "table" or not build or not build.spec then return out end
	local used = {}
	for i, entry in ipairs(plan.passives.next) do
		local name = type(entry) == "table" and entry.node or entry
		for _, node in ipairs(findNodes(build.spec, name)) do
			if not used[node.id] and not node.alloc then
				used[node.id] = true
				t_insert(out, { node = node, order = i, why = type(entry) == "table" and entry.why or nil })
				break
			end
		end
	end
	return out
end

C.showOnTree = true

-- Numbered badges on the passive tree for the recommended nodes.
local function hookTree()
	if C.treeHooked or type(common) ~= "table" or not common.classes then return end
	local cls = common.classes.PassiveTreeView
	if not cls or not rawget(cls, "Draw") then return end
	C.treeHooked = true
	local orig = cls.Draw
	cls.Draw = function(self, build, viewPort, inputEvents, ...)
		local res = { orig(self, build, viewPort, inputEvents, ...) }
		if C.showOnTree and C.plan and build and build.spec and build.spec.tree then
			local ok, err = pcall(function()
				local tree = build.spec.tree
				local scale = m_min(viewPort.width, viewPort.height) / tree.size * self.zoom
				local offX = self.zoomX + viewPort.x + viewPort.width / 2
				local offY = self.zoomY + viewPort.y + viewPort.height / 2
				SetDrawLayer(nil, 95)
				for _, rec in ipairs(C.PlanNodes(build)) do
					local node = rec.node
					if node.x and node.y then
						local x, y = node.x * scale + offX, node.y * scale + offY
						if x > viewPort.x and x < viewPort.x + viewPort.width and y > viewPort.y and y < viewPort.y + viewPort.height then
							local r = m_max(10, 60 * scale / self.zoom ^ 0.2)
							SetDrawColor(0.1, 1, 0.4, 0.9)
							DrawImage(nil, x - r, y - r, r * 2, 3)
							DrawImage(nil, x - r, y + r - 3, r * 2, 3)
							DrawImage(nil, x - r, y - r, 3, r * 2)
							DrawImage(nil, x + r - 3, y - r, 3, r * 2)
							SetDrawColor(0, 0, 0, 0.85)
							DrawImage(nil, x + r - 4, y - r - 6, 26, 20)
							DrawString(x + r + 9, y - r - 5, "CENTER_X", 18, "VAR BOLD", "^x33FF77" .. rec.order)
						end
					end
				end
				SetDrawColor(1, 1, 1)
			end)
			if not ok then C.status = "트리 표시 오류: " .. tostring(err) end
		end
		return unpack(res)
	end
end

-- Recommended node tooltip hint
local gemColorCode = { [1] = "^xE05030", [2] = "^x70FF70", [3] = "^x7070FF" }
local function gemChip(build, name)
	if type(name) ~= "string" or name == "" then return nil end
	local col = "^7"
	local data = build and build.data
	if data and data.gemForBaseName then
		local id = data.gemForBaseName[name:lower()] or data.gemForBaseName[(name .. " support"):lower()]
		local g = id and data.gems and data.gems[id]
		local c = g and g.grantedEffect and g.grantedEffect.color
		if c and gemColorCode[c] then col = gemColorCode[c] end
	end
	return col .. T(name) .. "^7"
end

-- ---------------------------------------------------------------- PoB-native sets
-- The plan is materialised as PoB tree / skill / item sets titled "AI 추천 …",
-- so it can be browsed with PoB's own Tree, Skills and Items tabs (and their
-- set dropdowns) exactly like any imported build. The user's own sets stay
-- active; buttons switch views and back.

local AI_PREFIX = "AI 추천"

local function isAI(title) return type(title) == "string" and title:sub(1, #AI_PREFIX) == AI_PREFIX end

local function removeAISpecs(tt)
	for i = #tt.specList, 1, -1 do
		if isAI(tt.specList[i].title) and i ~= tt.activeSpec then
			table.remove(tt.specList, i)
			if tt.activeSpec > i then tt.activeSpec = tt.activeSpec - 1 end
		end
	end
end

local function applyTree(build, plan)
	local tt = build.treeTab
	local cur = build.spec
	if not tt or not cur then return nil end
	removeAISpecs(tt)
	local spec = getMake()("PassiveSpec", build, cur.treeVersion)
	spec.title = AI_PREFIX .. " 트리 · " .. os.date("%m/%d %H:%M")
	spec.jewels = copyTable(cur.jewels or {})
	spec:RestoreUndoState(cur:CreateUndoState())
	if spec.BuildClusterJewelGraphs then spec:BuildClusterJewelGraphs() end
	local done = 0
	for _, entry in ipairs((plan.passives and plan.passives.next) or {}) do
		local name = type(entry) == "table" and entry.node or entry
		spec:BuildAllDependsAndPaths()
		for _, node in ipairs(findNodes(spec, name)) do
			if not node.alloc and node.path then
				spec:AllocNode(node)
				done = done + 1
				break
			end
		end
	end
	spec:BuildAllDependsAndPaths()
	t_insert(tt.specList, spec)
	return #tt.specList, done
end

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

local function applySkills(build, plan)
	local st = build.skillsTab
	if not st or not st.skillSets then return {} end
	-- drop previous AI skill sets
	for i = #st.skillSetOrderList, 1, -1 do
		local id = st.skillSetOrderList[i]
		if id ~= st.activeSkillSetId and st.skillSets[id] and isAI(st.skillSets[id].title) then
			st:DeleteSkillSet(id, i)
		end
	end
	local origId = st.activeSkillSetId
	local created = {}
	for _, stage in ipairs({ { "early", "초반" }, { "mid", "중반" }, { "late", "후반" } }) do
		local any = false
		for _, sk in ipairs(plan.skills or {}) do
			if type(sk[stage[1]]) == "table" and #sk[stage[1]] > 0 then any = true end
		end
		if any then
			local set = st:NewSkillSet(nil, AI_PREFIX .. " 스킬 · " .. stage[2])
			st:SetActiveSkillSet(set.id)
			for _, sk in ipairs(plan.skills or {}) do
				if type(sk.skill) == "string" then
					local gems = { { sk.skill, 20 } }
					for _, sup in ipairs(sk[stage[1]] or {}) do
						if type(sup) == "string" then t_insert(gems, { sup, 1 }) end
					end
					addGroup(st, AI_PREFIX .. " " .. stage[2], gems)
				end
			end
			t_insert(created, { id = set.id, stage = stage[2] })
		end
	end
	st:SetActiveSkillSet(origId)
	return created
end

local function findUnique(name)
	local db = main.uniqueDB and main.uniqueDB.list
	if not db or type(name) ~= "string" then return nil end
	local want = name:lower()
	for fullName, item in pairs(db) do
		local title = (item.title or fullName):lower()
		if title == want or fullName:lower() == want then return item end
	end
end

local function applyItems(build, plan)
	local it = build.itemsTab
	if not it or not it.itemSets then return nil, 0 end
	for i = #it.itemSetOrderList, 1, -1 do
		local id = it.itemSetOrderList[i]
		if id ~= it.activeItemSetId and it.itemSets[id] and isAI(it.itemSets[id].title) then
			it:DeleteItemSet(id, i)
		end
	end
	local set = it:CopyItemSet(it.activeItemSetId, AI_PREFIX .. " 장비")
	local placed = 0
	local adv = _G.PoBKoreanAdvisor
	local function place(item, slotName)
		if not item then return end
		local copy = getMake()("Item", item.raw or item:BuildRaw())
		if copy.BuildModList then copy:BuildModList() end
		it:AddItem(copy, true)
		local slots = {}
		if slotName and set[slotName] then
			slots = { slotName }
		elseif adv and adv.candidateSlots then
			slots = adv.candidateSlots(build, copy)
		end
		if slots[1] and set[slots[1]] then
			set[slots[1]].selItemId = copy.id
			placed = placed + 1
		end
	end
	for _, b in ipairs(plan.buy or {}) do
		place(findUnique(b.item), nil)
	end
	-- inventory items the coach or the advisor says to equip
	if adv and adv.results then
		for _, row in ipairs(adv.results) do
			if adv.finalVerdict(row) == "EQUIP" and row.slot then place(row.item, row.slot) end
		end
	end
	return set.id, placed
end

function C.ApplyAsSets()
	local build = main and main.modes and main.modes.BUILD
	if not build or not C.plan then return end
	local ok, err = pcall(function()
		C.aiSpec, C.aiNodes = applyTree(build, C.plan)
		C.aiSkillSets = applySkills(build, C.plan)
		C.aiItemSet, C.aiItems = applyItems(build, C.plan)
	end)
	if not ok then C.status = "PoB 세트 생성 오류: " .. tostring(err) end
	build.buildFlag = true
end

local saved
local function remember(build)
	if saved then return end
	saved = { spec = build.treeTab.activeSpec, skills = build.skillsTab.activeSkillSetId, items = build.itemsTab.activeItemSetId }
end

function C.ShowAI(kind, stageIdx)
	local build = main and main.modes and main.modes.BUILD
	if not build then return end
	remember(build)
	main:ClosePopup()
	if kind == "TREE" and C.aiSpec then
		build.treeTab:SetActiveSpec(C.aiSpec)
		build.viewMode = "TREE"
	elseif kind == "SKILLS" and C.aiSkillSets and C.aiSkillSets[stageIdx or 1] then
		build.skillsTab:SetActiveSkillSet(C.aiSkillSets[stageIdx or 1].id)
		build.viewMode = "SKILLS"
	elseif kind == "ITEMS" and C.aiItemSet then
		build.itemsTab:SetActiveItemSet(C.aiItemSet)
		build.viewMode = "ITEMS"
	end
	build.buildFlag = true
end

function C.ShowMine()
	local build = main and main.modes and main.modes.BUILD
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

local SECTIONS = { "요약", "패시브", "스킬·젬", "장비", "파밍·돈" }
C.section = 1

local function sectionLines(build, idx)
	local p = C.plan or {}
	local L = {}
	local function add(s) t_insert(L, s) end
	if idx == 1 then
		add("^xFFD700지금 할 일")
		for i, s in ipairs(p.todo or {}) do add(s_format("^x33FF77%d. ^7%s", i, tostring(s))) end
		add("")
		local nodes = C.PlanNodes(build)
		add(s_format("^xFFD700다음 패시브 ^7%d개 (트리에 초록 번호로 표시)", #nodes))
		local names = {}
		for i, rec in ipairs(nodes) do if i <= 6 then t_insert(names, s_format("%d.%s", rec.order, T(rec.node.dn))) end end
		add("^7" .. t_concat(names, "  "))
		add("")
		add("^xFFD700주력 스킬")
		for i, sk in ipairs(p.skills or {}) do
			if i > 3 then break end
			local sup = {}
			for _, n in ipairs(sk.mid or sk.early or {}) do t_insert(sup, gemChip(build, n)) end
			add(s_format("%s ^8(%s)^7  + %s", gemChip(build, sk.skill) or "?", tostring(sk.role or ""), t_concat(sup, ", ")))
		end
		add("")
		add("^xFFD700사세요")
		for i, b in ipairs(p.buy or {}) do if i <= 3 then add(s_format("^xFFD700· ^7%s  ^xFFD700%s", T(b.item or "?"), tostring(b.price or ""))) end end
	elseif idx == 2 then
		local nodes = C.PlanNodes(build)
		add("^xFFD700추천 순서 ^8(트리 탭에서 초록 번호로 보여요)")
		for _, rec in ipairs(nodes) do
			add(s_format("^x33FF77%2d ^7%s  ^8%s", rec.order, T(rec.node.dn), tostring(rec.why or "")))
		end
		if #nodes == 0 then add("^8트리에서 찾은 추천 노드가 없어요") end
		add("")
		add("^xFFD700멈추는 지점")
		add("^7" .. tostring(p.passives and p.passives.stop or "-"))
	elseif idx == 3 then
		for _, sk in ipairs(p.skills or {}) do
			add(s_format("%s ^8%s", gemChip(build, sk.skill) or "?", tostring(sk.role or "")))
			for _, st in ipairs({ { "early", "초반" }, { "mid", "중반" }, { "late", "후반" } }) do
				local chips = {}
				for _, n in ipairs(sk[st[1]] or {}) do t_insert(chips, gemChip(build, n)) end
				if #chips > 0 then add(s_format("   ^8%s ^7%s", st[2], t_concat(chips, "  "))) end
			end
			if sk.note then add("   ^8" .. tostring(sk.note)) end
			add("")
		end
	elseif idx == 4 then
		local function list(title, col, items, fmt)
			if not items or #items == 0 then return end
			add(col .. title)
			for _, it in ipairs(items) do add("^7· " .. fmt(it)) end
			add("")
		end
		list("사세요", "^xFFD700", p.buy, function(b) return s_format("%s  ^xFFD700%s  ^8%s", T(b.item or "?"), tostring(b.price or ""), tostring(b.why or "")) end)
		list("잠깐 끼세요", "^x33FF77", p.equip, function(e) return s_format("%s ^8(%s) %s", T(e.item or "?"), T(e.slot or ""), tostring(e.why or "")) end)
		list("모으세요", "^x70C0FF", p.collect, function(x) return T(tostring(x)) end)
		list("파세요", "^xFFD700", p.sell, function(x) return T(tostring(x)) end)
		list("버리세요", "^x999999", p.trash, function(x) return T(tostring(x)) end)
	else
		local f = p.farming or {}
		for _, kv in ipairs({ { "where", "어디서" }, { "target", "목표" }, { "setup", "세팅" }, { "waystone", "경로석" }, { "atlas", "아틀라스" }, { "tablets", "서판" } }) do
			if f[kv[1]] and f[kv[1]] ~= "" then
				add("^xFFD700" .. kv[2])
				add("^7" .. tostring(f[kv[1]]))
			end
		end
		add("")
		add("^xFFD700돈 벌기")
		for _, m in ipairs(p.money or {}) do add("^7· " .. tostring(m)) end
	end
	return L
end

function C.OpenDashboard()
	local mk = getMake()
	local build = main and main.modes and main.modes.BUILD
	if not C.plan then
		local js = readFile("ko_coach_plan.json")
		C.plan = js and require("dkjson").decode(js) or nil
		if C.plan and not C.aiSpec then C.ApplyAsSets() end
	end
	if not C.plan then
		return C.OpenPopup() -- text view / first run
	end
	local controls = {}
	local function reopen() main:ClosePopup() C.OpenDashboard() end
	for i, name in ipairs(SECTIONS) do
		local b = mk("ButtonControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20 + (i - 1) * 112, 22, 106, 22 }, name, function() C.section = i reopen() end)
		b.locked = function() return C.section == i end
		controls["tab" .. i] = b
	end
	t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, 52, 0, 14 }, function()
		return "^8" .. (C.status ~= "" and C.status or s_format("이번 달 $%.2f / $%.0f", C.Spent(), C.budget))
	end))
	local y = 74
	local lines = {}
	for _, raw in ipairs(sectionLines(build, C.section)) do
		for _, w in ipairs(wrap(raw)) do t_insert(lines, w) end
	end
	for i = 1, m_min(#lines, 34) do
		t_insert(controls, mk("LabelControl", { "TOPLEFT", nil, "TOPLEFT" }, { 20, y, 0, 16 }, lines[i]))
		y = y + 18
	end
	y = y + 12
	-- PoB-native views of the AI plan
	controls.viewTree = mk("ButtonControl", nil, { -300, y, 130, 22 }, "AI 트리 보기", function() C.ShowAI("TREE") end)
	controls.viewTree.enabled = function() return C.aiSpec ~= nil end
	controls.viewSkill = mk("ButtonControl", nil, { -160, y, 130, 22 }, "AI 스킬 보기", function() C.ShowAI("SKILLS", C.section == 3 and 2 or 1) end)
	controls.viewSkill.enabled = function() return C.aiSkillSets ~= nil and #C.aiSkillSets > 0 end
	controls.viewItems = mk("ButtonControl", nil, { -20, y, 130, 22 }, "AI 장비 보기", function() C.ShowAI("ITEMS") end)
	controls.viewItems.enabled = function() return C.aiItemSet ~= nil end
	controls.mine = mk("ButtonControl", nil, { 140, y, 150, 22 }, "내 세트로 돌아가기", function() C.ShowMine() end)
	controls.mine.enabled = function() return saved ~= nil end
	y = y + 30
	controls.tree = mk("ButtonControl", nil, { -300, y, 130, 20 }, function()
		return C.showOnTree and "트리 표시: 켜짐" or "트리 표시: 꺼짐"
	end, function()
		C.showOnTree = not C.showOnTree
		if C.showOnTree and build then build.viewMode = "TREE" main:ClosePopup() end
	end)
	controls.run = mk("ButtonControl", nil, { -150, y, 110, 20 }, function()
		return C.running and "코칭 중..." or "다시 코칭"
	end, function() C.Run("수동") end)
	controls.auto = mk("ButtonControl", nil, { -20, y, 130, 20 }, function()
		return C.auto and "자동 코칭: 켜짐" or "자동 코칭: 꺼짐"
	end, function() C.auto = not C.auto end)
	controls.key = mk("ButtonControl", nil, { 110, y, 80, 20 }, "키 설정", function() main:ClosePopup() C.OpenKeyPopup() end)
	controls.guide = mk("ButtonControl", nil, { 200, y, 90, 20 }, "가이드", function() main:ClosePopup() C.OpenGuidePopup() end)
	controls.text = mk("ButtonControl", nil, { 300, y, 60, 20 }, "원문", function() main:ClosePopup() C.OpenPopup() end)
	controls.close = mk("ButtonControl", nil, { 370, y, 60, 20 }, "닫기", function() main:ClosePopup() end)
	main:OpenPopup(WIDTH, y + 34, "육성 코치" .. (C.updated and (" · " .. C.updated) or ""), controls, nil, nil, "close")
end

-- Automatic runs: on level-up (rate limited) and every couple of hours.
function C.Tick()
	pcall(hookTree)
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

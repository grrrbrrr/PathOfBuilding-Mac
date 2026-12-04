-- Korean display overlay for Path of Building (PoE2) on macOS.
--
-- Loaded by mac_entry.lua before upstream Launch.lua runs. It never edits the
-- upstream PoB Lua tree, so PoB's own in-app updater keeps working and every
-- update is translated by the same rules:
--
--   * DrawString / DrawStringWidth are wrapped so text is translated just
--     before it is drawn or measured (layout stays consistent).
--   * Exact strings (item, gem, unique, passive names, UI labels) come from
--     data/ko_names*.lua and data/ko_ui.lua.
--   * Modifier lines are matched as templates: numbers are replaced by '#',
--     looked up in data/ko_stats.lua, and the numbers put back in order.
--   * Search boxes accept Hangul: matchOrPattern and the gem search also try
--     the Korean name of whatever they compare against.
--
-- Turn it off by creating ~/Library/Application Support/<app>/ko_disabled.

local dir = ...
dir = dir or ""

local function ConLog(fmt, ...)
	if ConPrintf then
		pcall(ConPrintf, "[ko] " .. fmt, ...)
	end
end

local userDir = os.getenv("POB_MAC_USER_DIR")
if userDir then
	local f = io.open(userDir .. "/ko_disabled", "r")
	if f then
		f:close()
		ConLog("disabled by ko_disabled marker")
		return
	end
end

local s_find, s_sub, s_gsub, s_match, s_lower, s_byte = string.find, string.sub, string.gsub, string.match, string.lower, string.byte
local t_concat, t_insert = table.concat, table.insert

-- Dictionaries are refreshed weekly in the repo (ko-dict-refresh workflow) and
-- downloaded at startup into App Support, so translations follow game updates
-- without reinstalling. The copy in the bundle is the fallback.
local RAW_BASE = "https://raw.githubusercontent.com/grrrbrrr/PathOfBuilding-Mac/master/macos/ko/data/"
local DATA_FILES = { "ko_names.lua", "ko_stats.lua", "ko_names_manual.lua", "ko_ui.lua", "ko_names_game.lua", "ko_stats_game.lua", "ko_trade_stats.lua", "passive_ids.lua" }
local downloadDir = userDir and (userDir .. "/ko_data/")

local function loadTable(path)
	local chunk = loadfile(path)
	if not chunk then return nil end
	local ok, data = pcall(chunk)
	if ok and type(data) == "table" and next(data) ~= nil then
		return data
	end
	return nil
end

local function loadData(name)
	if downloadDir then
		local data = loadTable(downloadDir .. name)
		if data then
			return data
		end
	end
	local chunk, err = loadfile(dir .. "data/" .. name)
	if not chunk then
		if not s_find(name, "_game") then ConLog("missing %s: %s", name, tostring(err)) end
		return {}
	end
	local ok, data = pcall(chunk)
	if not ok or type(data) ~= "table" then
		ConLog("bad %s: %s", name, tostring(data))
		return {}
	end
	return data
end

-- ---------------------------------------------------------------------------
-- Dictionaries
-- ---------------------------------------------------------------------------

local exact = {}      -- English -> Korean
local templates = {}  -- English template ('#' for numbers) -> Korean template

local function addExact(en, ko, override)
	if type(en) ~= "string" or type(ko) ~= "string" or en == "" or ko == "" then
		return
	end
	if override or not exact[en] then
		exact[en] = ko
	end
end

local function addTemplate(en, ko, override)
	if override or not templates[en] then
		templates[en] = ko
	end
end

-- Lowest priority first; later sources override: UI labels, then hand
-- translated passive names, then the official game text.
local function loadDictionaries()
	-- UI strings: a '#' marks a number, like the stat templates.
	for en, ko in pairs(loadData("ko_ui.lua")) do
		if s_find(en, "#", 1, true) then
			addTemplate(en, ko, true)
		else
			addExact(en, ko, true)
		end
	end
	for en, ko in pairs(loadData("ko_names_manual.lua")) do addExact(en, ko, true) end
	for en, ko in pairs(loadData("ko_names.lua")) do addExact(en, ko, true) end
	for _, pair in ipairs(loadData("ko_stats.lua")) do addTemplate(pair[1], pair[2], true) end
	-- Official client text pulled straight from the PoE2 patch CDN wins over all.
	for en, ko in pairs(loadData("ko_names_game.lua")) do addExact(en, ko, true) end
	for _, pair in ipairs(loadData("ko_stats_game.lua")) do addTemplate(pair[1], pair[2], true) end
end
loadDictionaries()

-- ---------------------------------------------------------------------------
-- Number tokenising
-- ---------------------------------------------------------------------------

-- Scan `s` and replace each number (optionally signed, with thousands
-- separators / decimals, or a "(10-20)" roll range) by '#'. Returns the key
-- and the list of original tokens.
local function isDigit(b) return b and b >= 48 and b <= 57 end

local function tokenize(s)
	local out, toks = {}, {}
	local i, n = 1, #s
	local last = 1
	while i <= n do
		local b = s_byte(s, i)
		local start, stop
		-- optional sign
		local j = i
		if (b == 43 or b == 45) then -- + -
			j = i + 1
		end
		local bj = s_byte(s, j)
		if bj == 40 then -- '(' range like (10-20) or (1.5-2)
			local rs, re = s_find(s, "^%(%-?[%d%.]+%-%-?[%d%.]+%)", j)
			if rs then
				start, stop = i, re
			end
		elseif isDigit(bj) then
			-- don't split words such as "x2abc"; require a non-letter before
			local prev = i > 1 and s_byte(s, i - 1)
			if not (prev and ((prev >= 65 and prev <= 90) or (prev >= 97 and prev <= 122))) then
				local _, re = s_find(s, "^%d[%d,]*%.?%d*", j)
				start, stop = i, re
				-- trailing comma belongs to the sentence, not the number
				while s_byte(s, stop) == 44 do stop = stop - 1 end
			end
		end
		if start and (b ~= 45 or i == 1 or not s_find(s_sub(s, i - 1, i - 1), "%w")) then
			t_insert(out, s_sub(s, last, start - 1))
			t_insert(out, "#")
			t_insert(toks, s_sub(s, start, stop))
			i = stop + 1
			last = i
		else
			i = i + 1
		end
	end
	if #toks == 0 then
		return s, toks
	end
	t_insert(out, s_sub(s, last))
	return t_concat(out), toks
end

local function fillTemplate(tpl, toks)
	-- "{#n}": n-th number of the English line (game templates, Korean word
	-- order may differ); plain "#": next number in order.
	local res = s_gsub(tpl, "{#(%d+)}", function(n)
		return toks[tonumber(n)] or "#"
	end)
	if s_find(res, "#", 1, true) then
		local idx = 0
		res = s_gsub(res, "#", function()
			idx = idx + 1
			return toks[idx] or "#"
		end)
	end
	return res
end

-- ---------------------------------------------------------------------------
-- Translation
-- ---------------------------------------------------------------------------

local function hasLetters(s)
	return s_find(s, "%a") ~= nil
end

local translateCore

-- Translate a single piece of text that contains no colour codes or newlines.
local function translatePiece(s)
	local lead, core, trail = s_match(s, "^(%s*)(.-)(%s*)$")
	if core == "" or not hasLetters(core) then
		return s
	end
	local res = translateCore(core)
	if res then
		return lead .. res .. trail
	end
	return s
end

translateCore = function(core, depth)
	local hit = exact[core]
	if hit then return hit end
	local key, toks = tokenize(core)
	if #toks > 0 then
		local tpl = templates[key]
		if tpl then return fillTemplate(tpl, toks) end
	else
		local tpl = templates[core]
		if tpl then return (s_gsub(tpl, "{#%d+}", "#")) end
	end
	depth = depth or 0
	if depth > 2 then return nil end
	-- "Label: value" / "Label:"
	local label, sep, rest = s_match(core, "^([^:]-)(:%s*)(.*)$")
	if label and label ~= "" and hasLetters(label) then
		local kl = exact[label] or exact[label .. ":"]
		if not kl then
			local lk, lt = tokenize(label)
			local tpl = #lt > 0 and templates[lk]
			if tpl then kl = fillTemplate(tpl, lt) end
		end
		if kl then
			kl = s_gsub(kl, ":$", "")
			if rest == "" then
				return kl .. sep
			end
			return kl .. sep .. (translateCore(rest, depth + 1) or rest)
		end
	end
	-- stat change lines: "+12 Intelligence", "-100 Total Spirit (-50.0%)"
	local num, statLabel, paren = s_match(core, "^([%+%-][%d%.,]+%%?) ([%a][%a%s']-)(%s*%b())$")
	if not num then
		num, statLabel = s_match(core, "^([%+%-][%d%.,]+%%?) ([%a][%a%s']-)$")
		paren = ""
	end
	if num and statLabel then
		local kl = exact[statLabel] or exact[statLabel .. ":"]
		if kl then return (s_gsub(kl, ":$", "")) .. " " .. num .. paren end
	end
	-- "Support Gem II": tiered support gems
	local base, roman = s_match(core, "^(.-) ([IVX]+)$")
	if base and exact[base] then
		return exact[base] .. " " .. roman
	end
	-- "A, B, C" lists (socket group summaries)
	if s_find(core, ", ", 1, true) then
		local out, any = {}, false
		for part in (core .. ", "):gmatch("(.-), ") do
			local t = translateCore(part, depth + 1)
			if t then any = true end
			t_insert(out, t or part)
		end
		if any then
			return t_concat(out, ", ")
		end
	end
	-- "Name (extra)"
	local name, extra = s_match(core, "^(.-)%s+(%b())$")
	if name and exact[name] then
		return exact[name] .. " " .. (translateCore(s_sub(extra, 2, -2), depth + 1) and ("(" .. translateCore(s_sub(extra, 2, -2), depth + 1) .. ")") or extra)
	end
	return nil
end

-- Full string: split on newlines and colour escapes (^0-^9, ^xRRGGBB).
local cache, cacheSize = {}, 0
local CACHE_LIMIT = 40000

-- A line whose words are coloured separately ("Is the enemy ^xFF0000Burning^7?")
-- is translated as a whole, then the coloured words are recoloured in Korean.
local COLOR_PAT = "%^x%x%x%x%x%x%x"
local function splitColors(line)
	local segs, pos = {}, 1
	local cur = nil
	while pos <= #line do
		local cs, ce = s_find(line, COLOR_PAT, pos)
		local ds, de = s_find(line, "%^%d", pos)
		local bs, be = cs, ce
		if ds and (not bs or ds < bs) then bs, be = ds, de end
		if not bs then
			t_insert(segs, { cur, s_sub(line, pos) })
			break
		end
		if bs > pos then t_insert(segs, { cur, s_sub(line, pos, bs - 1) }) end
		cur = s_sub(line, bs, be)
		pos = be + 1
	end
	return segs
end

local function translateWholeLine(line)
	local segs = splitColors(line)
	if #segs < 2 then return nil end
	local plain = {}
	for _, sg in ipairs(segs) do t_insert(plain, sg[2]) end
	local full = t_concat(plain)
	local lead, core, trail = s_match(full, "^(%s*)(.-)(%s*)$")
	if core == "" or not hasLetters(core) then return nil end
	local res = translateCore(core)
	if not res then return nil end
	local baseColor = segs[1][1] or ""
	for i, sg in ipairs(segs) do
		local c, txt = sg[1], sg[2]:match("^%s*(.-)%s*$")
		if i > 1 and c and c ~= baseColor and txt ~= "" then
			local tk = exact[txt] or txt
			local a, b = s_find(res, tk, 1, true)
			if a then
				res = s_sub(res, 1, a - 1) .. c .. tk .. (baseColor ~= "" and baseColor or "^7") .. s_sub(res, b + 1)
			end
		end
	end
	return baseColor .. lead .. res .. trail
end

local function translate(text)
	if type(text) ~= "string" or text == "" then
		return text
	end
	local cached = cache[text]
	if cached then return cached end
	local res
	if not hasLetters(text) then
		res = text
	else
		local parts = {}
		local pos, n = 1, #text
		while pos <= n do
			local cs, ce = s_find(text, "%^x%x%x%x%x%x%x", pos)
			local ds, de = s_find(text, "%^%d", pos)
			local ns, ne = s_find(text, "\n", pos, true)
			-- earliest delimiter
			local bs, be = cs, ce
			if ds and (not bs or ds < bs) then bs, be = ds, de end
			if ns and (not bs or ns < bs) then bs, be = ns, ne end
			if not bs then
				t_insert(parts, translatePiece(s_sub(text, pos)))
				break
			end
			if bs > pos then
				t_insert(parts, translatePiece(s_sub(text, pos, bs - 1)))
			end
			t_insert(parts, s_sub(text, bs, be))
			pos = be + 1
		end
		res = t_concat(parts)
		if s_find(text, "%^") then
			-- lines still in English after per-segment translation: try whole-line
			local out, changed = {}, false
			local resLines, srcLines = {}, {}
			for l in (res .. "\n"):gmatch("([^\n]*)\n") do t_insert(resLines, l) end
			for l in (text .. "\n"):gmatch("([^\n]*)\n") do t_insert(srcLines, l) end
			if #resLines == #srcLines then
				for i, l in ipairs(srcLines) do
					local stripped = resLines[i]:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")
					if s_find(l, "%^") and s_find(stripped, "%a%a") then
						local w = translateWholeLine(l)
						if w then resLines[i] = w; changed = true end
					end
				end
				if changed then res = t_concat(resLines, "\n") end
			end
		end
	end
	if cacheSize >= CACHE_LIMIT then
		cache, cacheSize = {}, 0
	end
	cache[text] = res
	cacheSize = cacheSize + 1
	return res
end

-- Lower-case lookup used by search (PoB lower-cases what it compares).
local lowerExact, lowerTemplates
local function buildLower()
	lowerExact, lowerTemplates = {}, {}
	for en, ko in pairs(exact) do lowerExact[s_lower(en)] = ko end
	for en, ko in pairs(templates) do lowerTemplates[s_lower(en)] = ko end
end

local lowerCache, lowerCacheSize = {}, 0
local function translateLower(s)
	if type(s) ~= "string" or s == "" then return nil end
	local c = lowerCache[s]
	if c ~= nil then return c or nil end
	if not lowerExact then buildLower() end
	local key0 = s_match(s, "^%s*(.-)%s*$")
	local res = lowerExact[key0]
	if not res then
		local key, toks = tokenize(key0)
		local tpl = lowerTemplates[key]
		if tpl then res = fillTemplate(tpl, toks) end
	end
	if lowerCacheSize > CACHE_LIMIT then lowerCache, lowerCacheSize = {}, 0 end
	lowerCache[s] = res or false
	lowerCacheSize = lowerCacheSize + 1
	return res
end

local function hasNonAscii(s)
	return type(s) == "string" and s_find(s, "[\128-\255]") ~= nil
end

-- ---------------------------------------------------------------------------
-- Hooks
-- ---------------------------------------------------------------------------

-- Enable PoB's Unicode text-entry mode (EditControl accepts any non-control
-- character, and caret movement steps over whole UTF-8 sequences).
if type(_G.utf8) ~= "table" then
	local ok, mod = pcall(require, "lua-utf8")
	if ok and type(mod) == "table" then
		_G.utf8 = mod
	end
end

local suppress = 0
local classHooksDone = false
local searchHookDone = false
local editHooked, gemHooked = false, false

local function wrapMethod(class, name, wrapper)
	local orig = rawget(class, name)
	if type(orig) == "function" then
		class[name] = wrapper(orig)
		return true
	end
	return false
end

local downloadStarted = false
local function startDictionaryDownload()
	if downloadStarted or not downloadDir or type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then
		return
	end
	downloadStarted = true
	if MakeDir then pcall(MakeDir, downloadDir) end
	-- The overlay itself is refreshed too; mac_entry.lua prefers this copy
	-- next launch and falls back to the bundled one if it fails to load.
	pcall(launch.DownloadPage, launch, "https://raw.githubusercontent.com/grrrbrrr/PathOfBuilding-Mac/master/macos/ko/ko_overlay.lua", function(response, errMsg)
		if errMsg or type(response) ~= "table" or type(response.body) ~= "string" then return end
		if not loadstring(response.body) or not s_find(response.body, "PoBKorean", 1, true) then return end
		local f = io.open(downloadDir .. "ko_overlay.lua", "wb")
		if f then f:write(response.body) f:close() end
	end)
	for file, marker in pairs({ ["ko_advisor.lua"] = "PoBKoreanAdvisor", ["ko_coach.lua"] = "PoBKoreanCoach", ["ko_guide.lua"] = "PoBKoreanGuide" }) do
		pcall(launch.DownloadPage, launch, "https://raw.githubusercontent.com/grrrbrrr/PathOfBuilding-Mac/master/macos/ko/" .. file, function(response, errMsg)
			if errMsg or type(response) ~= "table" or type(response.body) ~= "string" then return end
			if not loadstring(response.body) or not s_find(response.body, marker, 1, true) then return end
			local f = io.open(downloadDir .. file, "wb")
			if f then f:write(response.body) f:close() end
		end)
	end
	-- Once every file has arrived, newer data is applied right away
	-- instead of waiting for the next launch.
	local pending, changed = #DATA_FILES, false
	local function finished()
		pending = pending - 1
		if pending == 0 and changed then
			pcall(loadDictionaries)
			cache, cacheSize = {}, 0
			ConLog("dictionaries refreshed")
		end
	end
	for _, name in ipairs(DATA_FILES) do
		local ok = pcall(launch.DownloadPage, launch, RAW_BASE .. name, function(response, errMsg)
			if errMsg or type(response) ~= "table" or type(response.body) ~= "string" then
				return finished()
			end
			local chunk = loadstring(response.body)
			if not chunk then return finished() end
			local ok, data = pcall(chunk)
			if not ok or type(data) ~= "table" or next(data) == nil then return finished() end
			local old = io.open(downloadDir .. name, "rb")
			local same = old and old:read("*a") == response.body
			if old then old:close() end
			if not same then
				local f = io.open(downloadDir .. name, "wb")
				if f then
					f:write(response.body)
					f:close()
					changed = true
				end
			end
			finished()
		end)
		if not ok then finished() end
	end
end

-- Item advisor (템 매니저): prefer the downloaded copy, fall back to bundled.
local function loadModuleFile(file)
	local chunk = downloadDir and loadfile(downloadDir .. file)
	local ok, res = false, nil
	if chunk then ok, res = pcall(chunk, dir) end
	if not ok or type(res) ~= "table" then
		chunk = loadfile(dir .. file)
		if chunk then ok, res = pcall(chunk, dir) end
	end
	if ok and type(res) == "table" then return res end
	ConLog("%s not loaded: %s", file, tostring(res))
end
local advisor = loadModuleFile("ko_advisor.lua")
loadModuleFile("ko_coach.lua")
loadModuleFile("ko_guide.lua")

local function installLateHooks()
	startDictionaryDownload()
	if advisor and not advisor.installed then pcall(advisor.install) end
	if not searchHookDone and type(string.matchOrPattern) == "function" then
		searchHookDone = true
		local orig = string.matchOrPattern
		string.matchOrPattern = function(self, pattern, ...)
			local r = orig(self, pattern, ...)
			if r or not hasNonAscii(pattern) then
				return r
			end
			local ko = translateLower(self)
			if ko then
				return orig(s_lower(ko), pattern, ...)
			end
			return r
		end
	end
	if classHooksDone or type(common) ~= "table" or type(common.classes) ~= "table" then
		return
	end
	local classes = common.classes
	local edit = classes.EditControl
	if edit and not editHooked and rawget(edit, "Draw") then
		editHooked = true
		-- Text the user typed must be drawn as typed.
		-- While the box has focus show exactly what is typed; otherwise show
		-- the Korean name (gem slots, labels and prompts are edit boxes too).
		wrapMethod(edit, "Draw", function(orig)
			return function(self, ...)
				if not self.hasFocus then
					return orig(self, ...)
				end
				suppress = suppress + 1
				local ok, err = pcall(orig, self, ...)
				suppress = suppress - 1
				if not ok then error(err, 0) end
			end
		end)
	end
	local gem = classes.GemSelectControl
	if gem and not gemHooked and rawget(gem, "BuildList") then
		gemHooked = true
		-- Gem search matches with string.match against " "..name:lower().
		wrapMethod(gem, "BuildList", function(orig)
			return function(self, buf, ...)
				if not hasNonAscii(buf) then
					return orig(self, buf, ...)
				end
				local origMatch = string.match
				string.match = function(s, p, ...)
					local r = origMatch(s, p, ...)
					if r or type(s) ~= "string" or not hasNonAscii(p) then
						return r
					end
					local lead = s_sub(s, 1, 1) == " " and " " or ""
					local ko = translateLower(lead == " " and s_sub(s, 2) or s)
					if ko then
						return origMatch(lead .. s_lower(ko), p, ...)
					end
					return r
				end
				local ok, res = pcall(orig, self, buf, ...)
				string.match = origMatch
				if not ok then error(res, 0) end
				return res
			end
		end)
	end
	classHooksDone = editHooked and gemHooked
end

local origDrawString = DrawString
local origDrawStringWidth = DrawStringWidth

if type(origDrawString) == "function" then
	DrawString = function(left, top, align, height, font, text, ...)
		if not classHooksDone or not searchHookDone or not downloadStarted or (advisor and not advisor.installed) then
			installLateHooks()
		end
		if suppress == 0 then
			text = translate(text)
		end
		return origDrawString(left, top, align, height, font, text, ...)
	end
end

if type(origDrawStringWidth) == "function" then
	DrawStringWidth = function(height, font, text, ...)
		if suppress == 0 then
			text = translate(text)
		end
		return origDrawStringWidth(height, font, text, ...)
	end
end

-- Exposed for tests and debugging from the PoB console.
_G.PoBKorean = {
	translate = translate,
	translateLower = translateLower,
	tokenize = tokenize,
	exactCount = function() local n = 0 for _ in pairs(exact) do n = n + 1 end return n end,
	templateCount = function() local n = 0 for _ in pairs(templates) do n = n + 1 end return n end,
}

ConLog("Korean overlay loaded")

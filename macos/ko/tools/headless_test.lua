-- Boot PoB (PoE2) headless with the Korean overlay injected before Launch.lua,
-- open a build and check translation and Korean search. Run with cwd = PoB
-- src/ and KO_DIR pointing at macos/ko/ (trailing slash).
local koDir = assert(os.getenv("KO_DIR"), "KO_DIR not set")
local failures = 0
local function check(name, cond, detail)
	print(("%s %s%s"):format(cond and "ok  " or "FAIL", name, detail and (" -- " .. tostring(detail)) or ""))
	if not cond then failures = failures + 1 end
end

local origDofile = dofile
dofile = function(path, ...)
	if path == "Launch.lua" and not KO_LOADED then
		KO_LOADED = true
		assert(loadfile(koDir .. "ko_overlay.lua"))(koDir)
	end
	return origDofile(path, ...)
end

local ok, err = pcall(dofile, "HeadlessWrapper.lua")
check("startup", ok and not (launch and launch.promptMsg), err or (launch and launch.promptMsg))
check("overlay loaded", PoBKorean ~= nil)
ok, err = pcall(newBuild)
check("newBuild", ok, err)
check("unicode text entry", main and main.unicode == true)
for _ = 1, 3 do pcall(runCallback, "OnFrame") end

local K = PoBKorean
check("stat line", K.translate("15% increased Attack Speed") == "공격 속도 15% 증가", K.translate("15% increased Attack Speed"))
check("ui label", K.translate("Total Life:") == "총 생명력:", K.translate("Total Life:"))
check("search hook ko", ("15% increased attack speed"):matchOrPattern("공격 속도") and true or false)
check("search hook en", ("15% increased attack speed"):matchOrPattern("attack") and true or false)

-- Passive tree search in Korean
local tv = build.treeTab.viewer
tv.searchParams = { "원천" }
local matched = false
for _, node in pairs(build.spec.nodes) do
	if node.dn == "Wellspring" then
		matched = tv:DoesNodeMatchSearchParams(build, node) and true or false
	end
end
check("tree search 원천 -> Wellspring", matched)

-- Passive name coverage of the live tree
local total, covered = 0, 0
for _, node in pairs(build.spec.nodes) do
	if node.dn and node.dn ~= "" and node.type ~= "ClassStart" then
		total = total + 1
		if K.translate(node.dn) ~= node.dn then covered = covered + 1 end
	end
end
print(("passive names translated: %d/%d"):format(covered, total))

-- Gem search in Korean
local gemSel = new("GemSelectControl", nil, {0, 0, 200, 20}, build.skillsTab, 1, function() end)
gemSel:BuildList("화염구")
local first = gemSel.list[1] and gemSel.gems[gemSel.list[1]]
check("gem search 화염구", first and first.name == "Fireball", first and first.name)

-- Typing Hangul into an edit box
local edit = new("EditControl", nil, {0, 0, 100, 20}, "", "Search", nil, 100)
edit:OnChar("화")
edit:OnChar("염")
check("edit accepts Hangul", edit.buf == "화염", edit.buf)

print(failures == 0 and "ALL OK" or ("FAILURES: " .. failures))
os.exit(failures == 0 and 0 or 1)

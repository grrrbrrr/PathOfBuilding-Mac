-- Smoke test for the Korean overlay, run in CI with LuaJIT:
--   luajit macos/ko/tools/selftest.lua <path to ko dir with trailing slash>
local dir = arg[1] or "macos/ko/"
ConPrintf = function(fmt, ...) print(string.format(fmt, ...)) end
DrawString = function() end
DrawStringWidth = function(_, _, text) return #text end
local chunk = assert(loadfile(dir .. "ko_overlay.lua"))
chunk(dir)
local K = assert(PoBKorean, "overlay did not register PoBKorean")
local cases = {
	{ "+52 to maximum Life", "생명력 최대치 +52" },
	{ "^7+(40-50) to maximum Life", "^7생명력 최대치 +(40-50)" },
	{ "15% increased Attack Speed", "공격 속도 15% 증가" },
	{ "Adds 3 to 5 Fire Damage", "화염 피해 3~5 추가" },
	{ "Fireball", "화염구" },
	{ "Chaos Inoculation", "카오스 면역" },
	{ "plain untranslated words", "plain untranslated words" },
}
local failed = 0
for _, c in ipairs(cases) do
	local got = K.translate(c[1])
	if got ~= c[2] then
		failed = failed + 1
		print(("FAIL %q -> %q (expected %q)"):format(c[1], got, c[2]))
	end
end
assert(K.translateLower("fireball") == "화염구", "lower-case lookup failed")
print(("names=%d templates=%d failed=%d"):format(K.exactCount(), K.templateCount(), failed))
os.exit(failed == 0 and 0 or 1)

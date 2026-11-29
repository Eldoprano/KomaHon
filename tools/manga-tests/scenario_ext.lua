local app = PLUGIN.app
app:showTab("browse", { tab = 2 }); shot("ext_01_list")
local s = app:top()
s:goPage(2); shot("ext_02_list_p2")
local row
for _, r in ipairs(app.extensions:list()) do if r.id == "mangakatana" then row = r end end
assert(row and not row.installed, "mangakatana available")
app.extensions:install(row)
assert(app.sources.mangakatana, "installed source registered")
s.tab = 1; s.page = 1; s:refresh(); shot("ext_03_sources")
print("EXT OK sources=" .. #app:sourceList())

local root = assert(arg[1])
G_reader_settings = require("luasettings"):open("/tmp/manga-ssh-access-settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local Access = dofile(root .. "/plugins/mangalibrary.koplugin/koreaderaccess.lua")

local calls = {}
local ui = {
    menu = { onShowMenu = function(_, tab) calls[#calls + 1] = { "menu", tab } end },
    SSH = {
        key_only_auth = true, SSH_port = 2222,
        running = false,
        isRunning = function(self) return self.running end,
        onToggleSSHServer = function(self)
            self.running = not self.running
            calls[#calls + 1] = { "ssh", self.running }
        end,
    },
}
local ok = Access.openSettings(ui)
assert(ok and calls[1][1] == "menu" and calls[1][2] == 2)
assert(not Access.openSettings({}))

local temp = "/tmp/manga-ssh-key-access-test"
local f = assert(io.open(temp, "w"))
f:write("ssh-ed25519 AAAAEXAMPLE local-test\n")
f:close()
assert(Access.toggleSSH(ui, temp))
assert(ui.SSH.running)
local status = assert(Access.sshStatus(ui))
assert(status.running and status.key_only and status.port == "2222")
assert(Access.toggleSSH(ui, temp))
assert(not ui.SSH.running)
ui.SSH.key_only_auth = false
assert(not Access.toggleSSH(ui, temp))
assert(#calls == 3, "Unsafe start called SSH plugin")
ui.SSH.key_only_auth = true
assert(not Access.toggleSSH(ui, "/no/such/authorized_keys"))
assert(#calls == 3)
f = assert(io.open(temp, "w")); f:write("\n"); f:close()
assert(not Access.toggleSSH(ui, temp))
assert(#calls == 3)
os.remove(temp)
assert(not Access.sshStatus({}))

-- Verify the real KOReader menu method and the second settings tab exist.
local FileManagerMenu = require("apps/filemanager/filemanagermenu")
assert(type(FileManagerMenu.onShowMenu) == "function")
local order = require("ui/elements/filemanager_menu_order")
assert(order["KOMenu:menu_buttons"][2] == "setting")
print("KOReader settings bridge and key-only SSH toggle: 14 checks passed")

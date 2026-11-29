-- Access to KOReader's native file-manager controls from the dedicated grid.
-- The file manager remains alive behind Manga Library's full-screen widget.
local Access = {}

function Access.openSettings(ui)
    local menu = ui and ui.menu
    if not menu or type(menu.onShowMenu) ~= "function" then
        return false, "KOReader settings are unavailable in this view."
    end
    -- KOReader's FileManagerMenu order is file browser, settings, tools, ...
    -- onShowMenu presents the native menu above the Library grid; closing it
    -- returns to that grid without disturbing the download queue.
    menu:onShowMenu(2)
    return true
end

function Access.sshStatus(ui)
    local ssh = ui and ui.SSH
    if not ssh or type(ssh.isRunning) ~= "function" or type(ssh.onToggleSSHServer) ~= "function" then
        return nil, "KOReader's SSH plugin is unavailable."
    end
    return {
        running = ssh:isRunning(),
        key_only = ssh.key_only_auth == true,
        port = tostring(ssh.SSH_port or "2222"),
    }
end

function Access.toggleSSH(ui, key_path)
    local status, err = Access.sshStatus(ui)
    if not status then return false, err end
    if not status.running then
        if not status.key_only then
            return false, "Enable key-only login in KOReader's SSH settings before starting the server."
        end
        local file = io.open(key_path, "r")
        if not file then
            return false, "No authorized SSH key is installed. Open KOReader settings for the key location."
        end
        local first_line = file:read("*l")
        file:close()
        if not first_line or not first_line:match("^%s*ssh%-%S+%s+%S+") then
            return false, "The authorized SSH key file appears empty or invalid."
        end
    end
    ui.SSH:onToggleSSHServer()
    return true
end

return Access

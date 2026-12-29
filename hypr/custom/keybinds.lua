-- ==============================================================================
-- User Custom Keybinds
-- Loaded after defaults in hyprland/keybinds.lua; never overwritten by updates.
-- ==============================================================================

local ipcCall = QS_IPC or "qs -c sekaipop ipc call "

-- Helper bind unbind before re-binding to guarantee custom precedence
local function safe_unbind(key)
    pcall(hl.unbind, key)
end

-- 0. Bare Super tap (hanya jalan kalau tap Win sendirian, tidak bocor saat Win+1 / Win+V)
safe_unbind("SUPER + SUPER_L")
safe_unbind("SUPER + SUPER_R")
hl.bind("SUPER + SUPER_L", hl.dsp.exec_cmd(ipcCall .. "launcherphone toggle"),
    { release = true, description = "Shell: Apps" })
hl.bind("SUPER + SUPER_R", hl.dsp.exec_cmd(ipcCall .. "launcherphone toggle"),
    { release = true, description = "Shell (more): Apps" })

-- 1. Browser Shortcut (Super + B)
hl.bind("SUPER + B", hl.dsp.exec_cmd(browser or "xdg-open 'https://'"),
    { description = "Apps: Browser" })

-- 2. KeyHints / Cheatsheet (Super + H)
-- Membuka cheatsheet corkboard SekaiPop yang menampilkan daftar semua shortcut aktif
hl.bind("SUPER + H", hl.dsp.exec_cmd(ipcCall .. "cheatsheet toggle"),
    { description = "Shell: Cheatsheet / Key hints" })

-- 3. Floating Mode (Super + V)
-- Unbind Super+V dari clipboard agar menjadi toggle floating window
safe_unbind("SUPER + V")
hl.bind("SUPER + V", hl.dsp.window.float({ action = "toggle" }),
    { description = "Windows: Toggle floating mode" })

-- 4. Clipboard History (Super + Shift + V)
-- Memindahkan clipboard history SekaiPop ke Super+Shift+V
hl.bind("SUPER + SHIFT + V", hl.dsp.exec_cmd(ipcCall .. "launcherphone toggleMode clip"),
    { description = "Utilities: Clipboard history" })

-- 5b. Mode HDMI (Super + Shift + D, padanan Win+P di Windows)
-- Menu: Presentasi (mirror layar laptop) / Monitor kedua (extend) / Matikan HDMI.
-- Pilihan disimpan ke monitors.lua, jadi tetap dipakai saat kabel dicabut-colok.
local homeDir = HOME or os.getenv("HOME") or ""
hl.bind("SUPER + SHIFT + D", hl.dsp.exec_cmd(homeDir .. "/.config/hypr/scripts/hdmi-mode.sh"),
    { description = "Display: Mode HDMI (presentasi/extend/off)" })

-- 5. Cast / Wireless Display (Super + K, mirip Win+K di Windows)
-- Miracast (Wi-Fi Direct, bukan Bluetooth) ke Smart TV. TV harus di mode
-- "Screen Mirroring" / "Wireless Display" dulu. Keyboard on-screen pindah ke Super+Shift+K.
safe_unbind("SUPER + K")
hl.bind("SUPER + K", hl.dsp.exec_cmd("gnome-network-displays"),
    { description = "Display: Cast / Wireless display (Miracast)" })
safe_unbind("SUPER + SHIFT + K")
hl.bind("SUPER + SHIFT + K", hl.dsp.exec_cmd(ipcCall .. "keyboard toggle"),
    { description = "Shell: Toggle on-screen keyboard" })

-- 5. Maximized Window / Fake Fullscreen (Ctrl + Super + F)
-- Memenuhi 1 workspace (menimpa tiling lain) tapi Bar atas tetap terlihat & jendela normal (bukan F11)
safe_unbind("CTRL + SUPER + F")
hl.bind("CTRL + SUPER + F", hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }),
    { description = "Windows: Maximize (keep bar)" })

-- 6. True Fullscreen (Super + Shift + F)
-- Fullscreen beneran (memenuhi seluruh layar menutupi bar)
safe_unbind("SUPER + F")
hl.bind("SUPER + SHIFT + F", hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }),
    { description = "Windows: Fullscreen" })

-- 7. Intelligent Alt+Tab (Cycle Windows, Bring to Top, and Preserve Fake Fullscreen)
-- Jika window saat ini sedang Fake Fullscreen (maximized), saat Alt+Tab jendela berikutnya otomatis maximized juga!
-- Jika sedang tiling biasa, hanya berpindah fokus secara natural.
local function smart_cycle(previous)
    local cur = hl.get_active_window()
    local was_maximized = (cur and cur.fullscreen == 1)

    hl.dispatch(hl.dsp.window.cycle_next({ prev = previous }))
    hl.dispatch(hl.dsp.window.bring_to_top())

    if was_maximized then
        local next_win = hl.get_active_window()
        if next_win and next_win.fullscreen ~= 1 then
            hl.dispatch(hl.dsp.window.fullscreen({ mode = "maximized", action = "set" }))
        end
    end
end

hl.bind("ALT + Tab", function()
    smart_cycle(false)
end, { description = "Windows: Cycle next window" })

hl.bind("ALT + SHIFT + Tab", function()
    smart_cycle(true)
end, { description = "Windows: Cycle previous window" })

-- 8. Move Active Window to Workspace (Follow & Silent)
-- Super + Ctrl + [1..0]: Pindahkan window aktif ke workspace tujuan DAN ikut pindah layar (follow = true)
-- Super + Shift + [1..0]: Pindahkan window aktif ke workspace tujuan SAJA, layar tetap di tempat (silent / follow = false)
for i = 1, 10 do
    local keyNum = (i % 10)
    -- Super + Ctrl + [1..0] -> bawa window + ikut pindah workspace
    hl.bind("CTRL + SUPER + " .. keyNum, function()
        hl.dispatch(hl.dsp.window.move({ workspace = i, follow = true }))
    end, { description = "Windows: Move window and follow to workspace " .. i })

    -- Super + Shift + [1..0] -> lempar window ke workspace tujuan (silent)
    hl.bind("SUPER + SHIFT + " .. keyNum, function()
        hl.dispatch(hl.dsp.window.move({ workspace = i, follow = false }))
    end, { description = "Windows: Move window silently to workspace " .. i })
end

-- 9. Screenshot Area via Tombol "Print" (PrtScn)
-- Tanpa menghapus Super+Shift+S / Super+Print, tombol Print saja langsung membuka region snip SekaiPop
safe_unbind("Print")
hl.bind("Print", hl.dsp.exec_cmd(ipcCall .. "region screenshot || grim -g \"$(slurp)\" - | wl-copy"),
    { description = "Utilities: Screen snip area (PrtScn)" })

-- 10. Voice-to-OpenCode global toggle (tanpa pindah workspace, auto-enter)
-- Super + Space: tekan sekali untuk mulai rekam, tekan lagi untuk stop + transkripsi + langsung kirim ke session OpenCode aktif.
-- Super + Shift + Space: batalkan rekaman yang sedang berjalan.
safe_unbind("SUPER + Space")
hl.bind("SUPER + Space", hl.dsp.exec_cmd("python3 " .. homeDir .. "/.config/hypr/scripts/opencode-voice.py toggle"),
    { description = "Utilities: Voice to OpenCode (toggle & auto-send)" })
safe_unbind("SUPER + SHIFT + Space")
hl.bind("SUPER + SHIFT + Space", hl.dsp.exec_cmd("python3 " .. homeDir .. "/.config/hypr/scripts/opencode-voice.py cancel"),
    { description = "Utilities (more): Cancel voice recording" })

-- Quick edit keybinds shortcut
hl.bind("CTRL + SUPER + ALT + Slash", hl.dsp.exec_cmd("xdg-open ~/.config/hypr/custom/keybinds.lua"),
    { description = "Shell (more): Edit user keybinds" })

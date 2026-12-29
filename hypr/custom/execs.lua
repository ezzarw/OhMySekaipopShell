-- Your own changes. Loaded after the defaults in hyprland/execs.lua; never overwritten.

hl.on("hyprland.start", function()
    local home = HOME or os.getenv("HOME") or ""
    -- Alert baterai <= 20% & auto-sleep <= 2% saat tidak dicas
    hl.exec_cmd(home .. "/.config/hypr/scripts/battery-alert.sh")
end)

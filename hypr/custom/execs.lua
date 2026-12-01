-- Your own changes. Loaded after the defaults in hyprland/execs.lua; never overwritten.
hl.on("hyprland.start", function()
    hl.exec_cmd("python3 " .. os.getenv("HOME") .. "/.config/quickshell/sekaipop/scripts/gcal_sync.py --watch 15")
end)

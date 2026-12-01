-- Your own changes. Loaded after the defaults in hyprland/general.lua; never overwritten.

hl.config({
    input = {
        sensitivity = 0.5, -- Rentang nilai dari -1.0 sampai 1.0 (0.0 adalah default/netral)

        touchpad = {
            scroll_factor = 0.8, -- Kecepatan scroll dua jari
        }
    },
    decoration = {
        blur = {
            enabled = true,
            size = 5,       -- Intensitas blur sedang (~60% / tidak terlalu kabur ekstrem)
            passes = 2,     -- 2 passes menjaga teks tetap bersih dan tajam
            noise = 0.01,
            contrast = 0.95,
            brightness = 0.95,
            vibrancy = 0.3,
            xray = false,
        }
    }
})

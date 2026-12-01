-- Your own changes. Loaded after the defaults in hyprland/rules.lua; never overwritten.

-- Kitty window rules: enable blur explicitly & set opacity
hl.window_rule({ match = { class = "^(kitty)$" }, no_blur = false })
hl.window_rule({ match = { class = "^(kitty)$" }, opacity = "0.85 0.75" })

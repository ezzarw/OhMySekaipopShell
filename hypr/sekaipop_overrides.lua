hl.layer_rule({ name = "sekaipop-region-no-anim", match = { namespace = "^sekaipop-region$" }, no_anim = true }) -- sekaipop:region-no-anim
hl.layer_rule({ name = "sekaipop-region-preview-no-anim", match = { namespace = "^sekaipop-region-preview$" }, no_anim = true }) -- sekaipop:region-preview-no-anim
hl.config({ ["general"] = { ["gaps_out"] = 14 } }) -- sekaipop:hypr:general.gaps_out
hl.config({ ["general"] = { ["gaps_in"] = 6 } }) -- sekaipop:hypr:general.gaps_in
hl.config({ ["decoration"] = { ["inactive_opacity"] = 1.00 } }) -- sekaipop:hypr:decoration.inactive_opacity
hl.config({ ["general"] = { ["border_size"] = 2 } }) -- sekaipop:hypr:general.border_size
hl.config({ ["input"] = { ["touchpad"] = { ["natural_scroll"] = true } } }) -- sekaipop:hypr:input.touchpad.natural_scroll
hl.config({ ["binds"] = { ["allow_workspace_cycles"] = false } }) -- sekaipop:hypr:binds.allow_workspace_cycles
hl.config({ ["misc"] = { ["animate_manual_resizes"] = true } }) -- sekaipop:hypr:misc.animate_manual_resizes
hl.config({ ["misc"] = { ["disable_hyprland_logo"] = true } }) -- sekaipop:hypr:misc.disable_hyprland_logo
hl.config({ ["animations"] = { ["enabled"] = true } }) -- sekaipop:hypr:animations.enabled
hl.config({ ["general"] = { ["layout"] = [==[dwindle]==] } }) -- sekaipop:hypr:general.layout
hl.animation({ leaf = "workspaces", enabled = true, speed = 7.00, bezier = "menu_decel", style = "slidefadevert" }) -- sekaipop:hypr:animation.workspaces
hl.config({ ["binds"] = { ["workspace_back_and_forth"] = false } }) -- sekaipop:hypr:binds.workspace_back_and_forth
pcall(hl.config, { ["general"] = { ["col"] = { ["active_border"] = "rgba(6c87ffee)", ["inactive_border"] = "rgba(26347dcc)" } } }) -- sekaipop:apptheme:hyprland

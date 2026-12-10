local c = require("groove.palette")

-- Mode badge colour per mode; everything else sits on the darkest background.
local modes = {
  normal = "focus",
  insert = "success",
  visual = "keyword",
  replace = "error",
  command = "warning",
  terminal = "path",
  inactive = "fg_faint",
}

local theme = {}
for mode, role in pairs(modes) do
  theme[mode] = {
    a = { fg = c.bg, bg = c[role], gui = "bold" },
    b = { fg = c.fg_muted, bg = c.bg0 },
    c = { fg = c.fg_muted, bg = c.bg0 },
  }
end
return theme

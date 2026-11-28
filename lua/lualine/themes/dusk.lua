-- Dusk lualine theme. Mode badge = accent fill with `bg` text (bold: UI badge);
-- branch violet; everything else gray on bg0/bg1.
local c = {
  bg0 = "#0b0e14",
  bg = "#11151c",
  bg1 = "#171c24",
  bg2 = "#1e232d",
  fg_faint = "#4d535e",
  fg_dim = "#767c87",
  fg_muted = "#9399a2",
  fg_sub = "#aeb5bd",
  red = "#f47b74",
  yellow = "#ecce7e",
  green = "#95ca89",
  cyan = "#77cfcf",
  blue = "#8bbcfb",
  violet = "#c3aaf3",
}

local function mode(accent)
  return {
    a = { fg = c.bg, bg = accent, gui = "bold" },
    b = { fg = c.violet, bg = c.bg1 },
    c = { fg = c.fg_muted, bg = c.bg0 },
    x = { fg = c.fg_muted, bg = c.bg0 },
    y = { fg = c.fg_muted, bg = c.bg1 },
    z = { fg = c.fg_sub, bg = c.bg2 },
  }
end

return {
  normal = mode(c.blue),
  insert = mode(c.green),
  visual = mode(c.violet),
  replace = mode(c.red),
  command = mode(c.yellow),
  terminal = mode(c.cyan),
  inactive = {
    a = { fg = c.fg_faint, bg = c.bg0 },
    b = { fg = c.fg_faint, bg = c.bg0 },
    c = { fg = c.fg_faint, bg = c.bg0 },
  },
}

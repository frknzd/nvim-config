local M = {}

function M.layout(options)
  return vim.tbl_extend("force", {
    wide_columns = 160,
    wide_lines = 38,
    standard_columns = 100,
    standard_lines = 28,
    compact_lines = 16,
    min_width = 26,
    min_height = 5,
    rail = 0.24,
    lower = 0.30,
    source = 0.6, -- share of the non-rail width; leaves Assembly ~60 cols at 200
  }, (options or {}).layout or {})
end

return M

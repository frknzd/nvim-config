-- satellite.nvim handler: an orange mark in the scrollbar for every line past the linestrip limit.
-- Registered from lua/plugins/satellite.lua before satellite's setup(); enable/disable it with
-- `handlers.linelength.enable` in the satellite opts.
local api = vim.api
local util = require("satellite.util")
local async = require("satellite.async")
local linestrip = require("linestrip")

local handler = {
  name = "linelength",
  config = {
    enable = true,
    overlap = true, -- draw on the bar itself; git signs keep the sign column
    priority = 5, -- below search (10), diagnostics and the cursor
    symbol = "─",
  },
}

-- Long rows per buffer, recomputed only when the buffer changes.
local cache = {} ---@type table<integer, {tick: integer, rows: integer[]}>

function handler.setup(config, update)
  handler.config = vim.tbl_deep_extend("force", handler.config, config)
  local group = api.nvim_create_augroup("satellite_linelength", {})
  -- satellite refreshes on TextChanged but not after typing in insert mode.
  api.nvim_create_autocmd("InsertLeave", { group = group, callback = update })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      cache[args.buf] = nil
    end,
  })
end

function handler.update(bufnr, winid)
  if not linestrip.is_enabled() or vim.bo[bufnr].buftype ~= "" then
    return {}
  end
  local tick = api.nvim_buf_get_changedtick(bufnr)
  local entry = cache[bufnr]
  if not entry or entry.tick ~= tick then
    entry = { tick = tick, rows = linestrip.long_rows(bufnr) }
    cache[bufnr] = entry
  end

  local marks = {} ---@type Satellite.Mark[]
  local pred = util.winbuf_pred(bufnr, winid)
  for _, row in async.ipairs(entry.rows) do
    if pred() == false then
      return {}
    end
    marks[#marks + 1] = {
      pos = util.row_to_barpos(winid, row),
      symbol = handler.config.symbol,
      highlight = "SatelliteLineLength",
    }
  end
  return marks
end

require("satellite.handlers").register(handler)

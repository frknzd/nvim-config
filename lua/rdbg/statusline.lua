-- Statusline-plugin integration for the contextual hint row.
--
-- Without a provider, rdbg.controls writes window-local 'statusline' values for
-- workspace panes. A plugin that rewrites the statusline itself (lualine with
-- globalstatus refreshes the current window's local value on every tick) would
-- race those writes. Instead the plugin renders the hint: while a workspace pane
-- is focused its regular components are hidden and one hint component remains;
-- everywhere else its statusline is untouched. Requiring this module is
-- side-effect free; M.lualine(opts) opts in.
local api = vim.api
local M = {}

local provider -- "lualine" once installed
local EVENT = "RdbgHint"

local function controls()
  local rdbg = package.loaded.rdbg
  local h = rdbg and rdbg.handle()
  return h and h.controls and not h.controls.disposed and h.controls or nil
end

-- True while a statusline plugin owns the hint row.
function M.active()
  return provider == "lualine" and package.loaded.lualine ~= nil
end

-- Columns available to the hint inside the provider's padding.
function M.width()
  local width = vim.o.laststatus == 3 and vim.o.columns or api.nvim_win_get_width(0)
  return math.max(0, width - 2)
end

local cache = {}

-- Escaped hint for the focused workspace pane, or nil. Memoized per event-loop
-- tick: lualine evaluates every component's cond within one refresh.
function M.text()
  local c = controls()
  if not c then
    return nil
  end
  local key = table.concat({ vim.uv.now(), api.nvim_get_current_win(), M.width(), tostring(c) }, ":")
  if cache.key ~= key then
    cache.key, cache.text = key, c:hint(M.width())
  end
  return cache.text
end

function M.visible()
  local text = M.text()
  return text ~= nil and text ~= ""
end

-- Ask the provider to re-render (focus/phase changed while it is idle).
function M.changed()
  cache = {}
  api.nvim_exec_autocmds("User", { pattern = EVENT, modeline = false })
end

local function hide_when_hint(component)
  if type(component) ~= "table" then
    component = { component }
  end
  local cond = component.cond
  component.cond = function(...)
    if M.visible() then
      return false
    end
    return cond == nil or cond(...)
  end
  return component
end

-- Mutates fully merged lualine opts. Call right before require("lualine").setup.
function M.lualine(opts)
  opts.sections = opts.sections or {}
  for _, name in ipairs({ "lualine_a", "lualine_b", "lualine_c", "lualine_x", "lualine_y", "lualine_z" }) do
    local section = opts.sections[name] or {}
    for i, component in ipairs(section) do
      section[i] = hide_when_hint(component)
    end
    opts.sections[name] = section
  end
  table.insert(opts.sections.lualine_c, 1, {
    function()
      return M.text() or ""
    end,
    cond = M.visible,
    padding = { left = 1, right = 1 },
  })
  provider = "lualine"
  local group = api.nvim_create_augroup("RdbgStatusline", { clear = true })
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = EVENT,
    callback = function()
      if package.loaded.lualine then
        require("lualine").refresh({ scope = "window", place = { "statusline" } })
      end
    end,
  })
  return opts
end

return M

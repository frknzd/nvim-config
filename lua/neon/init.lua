-- Per-character afterglow. Kitty supplies the actual bloom; this only animates
-- foreground highlights, leaving Groove and the buffer contents untouched.
local M = {}
local ns = vim.api.nvim_create_namespace("neon.afterglow")
local active, pending, attached, groups = {}, {}, {}, {}
local enabled, running, generation = true, false, 0
local opts = { duration = 420, interval = 33, max_chars = 96, color = "#9ffff0" }

local function rgb(value)
  return { math.floor(value / 65536) % 256, math.floor(value / 256) % 256, value % 256 }
end

local function foreground(buf, row, col)
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).fg or 0xdddddd
  local info = vim.inspect_pos(buf, row, col, { extmarks = false, syntax = true, treesitter = true, semantic_tokens = true })
  local color = normal
  for _, source in ipairs({ info.syntax or {}, info.treesitter or {}, info.semantic_tokens or {} }) do
    for _, item in ipairs(source) do
      local hl = vim.api.nvim_get_hl(0, { name = item.hl_group, link = false, create = false })
      color = hl.fg or color
    end
  end
  return color
end

local function remove(item)
  if vim.api.nvim_buf_is_valid(item.buf) then
    pcall(vim.api.nvim_buf_del_extmark, item.buf, ns, item.id)
  end
end

local function clear()
  for _, item in ipairs(active) do
    remove(item)
  end
  for _, item in ipairs(pending) do
    remove(item)
  end
  active, pending = {}, {}
  generation = generation + 1
  running = false
end

local function frame()
  local now, remaining = vim.uv.hrtime() / 1e6, {}
  -- on_bytes fires before extmarks are spliced. Zero-width anchors expand
  -- with the edit; only split them into UTF-8 character ranges afterwards.
  local seen = {}
  for _, item in ipairs(pending) do
    local valid = vim.api.nvim_buf_is_valid(item.buf) and vim.api.nvim_buf_is_loaded(item.buf)
    local pos = valid and vim.api.nvim_buf_get_extmark_by_id(item.buf, ns, item.id, { details = true }) or {}
    local detail = pos[3]
    if detail then
      for row = pos[1], detail.end_row do
        local line = vim.api.nvim_buf_get_lines(item.buf, row, row + 1, false)[1] or ""
        local col = row == pos[1] and pos[2] or 0
        local last = row == detail.end_row and detail.end_col or #line
        for start, char, finish in line:sub(col + 1, last):gmatch("()([%z\1-\127\194-\244][\128-\191]*)()") do
          local key = ("%d:%d:%d"):format(item.buf, row, col + start - 1)
          if not char:match("%s") and not seen[key] then
            seen[key] = true
            if #active >= opts.max_chars then
              remove(table.remove(active, 1))
            end
            local id = vim.api.nvim_buf_set_extmark(item.buf, ns, row, col + start - 1, {
              end_row = row,
              end_col = col + finish - 1,
              right_gravity = true,
              end_right_gravity = false,
              invalidate = true,
              undo_restore = false,
            })
            active[#active + 1] = { buf = item.buf, id = id, time = item.time }
          end
        end
      end
    end
    remove(item)
  end
  pending = {}
  local bright = rgb(tonumber(opts.color:sub(2), 16))
  for _, item in ipairs(active) do
    local age = (now - item.time) / opts.duration
    local valid = vim.api.nvim_buf_is_valid(item.buf) and vim.api.nvim_buf_is_loaded(item.buf)
    local pos = valid and vim.api.nvim_buf_get_extmark_by_id(item.buf, ns, item.id, { details = true }) or {}
    local detail = pos[3]
    if age >= 1 or not detail or detail.invalid or (pos[1] == detail.end_row and pos[2] == detail.end_col) then
      remove(item)
    else
      -- Resample the syntax color as Tree-sitter/LSP tokens arrive, rather than
      -- fading to a stale color captured before the new character was parsed.
      local base = foreground(item.buf, pos[1], pos[2])
      local step = math.min(11, math.floor(age * 12))
      local name = ("NeonAfterglow_%06x_%d"):format(base, step)
      if not groups[name] then
        local channels, strength = rgb(base), (1 - step / 12) ^ 2
        for i = 1, 3 do
          channels[i] = math.floor(channels[i] + (bright[i] - channels[i]) * strength)
        end
        vim.api.nvim_set_hl(0, name, { fg = ("#%02x%02x%02x"):format(unpack(channels)), bold = step < 3 })
        groups[name] = true
      end
      vim.api.nvim_buf_set_extmark(item.buf, ns, pos[1], pos[2], {
        id = item.id,
        end_row = detail.end_row,
        end_col = detail.end_col,
        hl_group = name,
        hl_mode = "combine",
        priority = 220,
        right_gravity = true,
        end_right_gravity = false,
        invalidate = true,
        undo_restore = false,
      })
      remaining[#remaining + 1] = item
    end
  end
  active = remaining
  if #active == 0 then
    running = false
    return
  end
  local current = generation
  vim.defer_fn(function()
    if current == generation then
      frame()
    end
  end, opts.interval)
end

local function attach(buf)
  if attached[buf] or vim.bo[buf].buftype ~= "" then
    return
  end
  attached[buf] = vim.api.nvim_buf_attach(buf, false, {
    on_bytes = function(_, b, _, row, col, _, _, _, _, _, _, new_bytes)
      if not enabled or not vim.api.nvim_get_mode().mode:match("^[iR]") or new_bytes == 0 or new_bytes > 256 then
        return
      end
      if #pending >= opts.max_chars then
        remove(table.remove(pending, 1))
      end
      local id = vim.api.nvim_buf_set_extmark(b, ns, row, col, {
        end_row = row,
        end_col = col,
        right_gravity = false,
        end_right_gravity = true,
        undo_restore = false,
      })
      pending[#pending + 1] = { buf = b, id = id, time = vim.uv.hrtime() / 1e6 }
      if not running then
        running = true
        local current = generation
        vim.schedule(function()
          if current == generation then
            frame()
          end
        end)
      end
    end,
    on_detach = function(_, b)
      attached[b] = nil
    end,
  })
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(value)
  enabled = value
  if not enabled then
    clear()
  end
end

function M.setup(config)
  clear()
  opts = vim.tbl_extend("force", opts, config or {})
  groups = {}
  local group = vim.api.nvim_create_augroup("NeonAfterglow", { clear = true })
  vim.api.nvim_create_autocmd("InsertEnter", {
    group = group,
    callback = function(event)
      attach(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      groups = {}
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = clear })
  vim.api.nvim_create_user_command("NeonToggle", function()
    M.set_enabled(not enabled)
  end, { desc = "Toggle typing afterglow", force = true })
end

return M

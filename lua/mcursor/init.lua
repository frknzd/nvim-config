-- Keymaps for Neovim's native multicursor (:h mcursor).
--
-- Model: drop cursors where you want them (<C-q>), move freely (other cursors stay put), then edit:
-- every change happens at all cursors live, as you type. <Esc> in Normal mode clears them.
-- Drawing: kitty draws real cursors (Neovim's TUI, or lua/termcursors inside tmux); see colors/groove.lua.
local M = {}
local api = vim.api

M.ns = api.nvim_create_namespace("nvim.multicursor")

--- Does the current buffer have multicursors?
function M.active(buf)
  return #api.nvim_buf_get_extmarks(buf or 0, M.ns, 0, -1, { limit = 1 }) > 0
end

--- Add a cursor at the main cursor's position (no-op if one is there already).
function M.place()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  if #api.nvim_buf_get_extmarks(0, M.ns, { row - 1, col }, { row - 1, col }, { limit = 1 }) == 0 then
    api.nvim_buf_set_extmark(0, M.ns, row - 1, col, {})
  end
end

function M.clear()
  api.nvim_buf_clear_namespace(0, M.ns, 0, -1)
end

--- Leave a cursor here and move the main cursor `count` lines down (1) or up (-1).
function M.line(direction)
  return function()
    local count = vim.v.count1
    M.place()
    vim.cmd("normal! " .. count .. (direction > 0 and "j" or "k"))
  end
end

--- Leave a cursor here and jump to the next/previous match of the word under the cursor.
function M.match(direction)
  return function()
    M.place()
    pcall(vim.cmd, "normal! " .. (direction > 0 and "*" or "#"))
  end
end

local function nmap(lhs, rhs, desc, mode)
  vim.keymap.set(mode or "n", lhs, rhs, { desc = desc })
end

--- <Esc> in Normal mode clears multicursors first; otherwise it keeps its previous behaviour
--- (LazyVim: clear hlsearch, stop snippet). Installed after the other keymaps so it can wrap them.
function M.wrap_esc()
  local orig = vim.fn.maparg("<Esc>", "n", false, true)
  vim.keymap.set("n", "<Esc>", function()
    if M.active() then
      M.clear()
      return ""
    end
    if orig.callback then
      local keys = orig.callback()
      return orig.expr == 1 and (keys or "") or ""
    end
    return orig.rhs or "<Esc>"
  end, { expr = true, replace_keycodes = true, desc = "Clear multicursors / " .. (orig.desc or "Escape") })
end

function M.setup()
  -- The main workflow: drop a cursor here (again on the same spot removes it); in Visual mode,
  -- one cursor per selected line.
  nmap("<C-q>", "Q", "Toggle multicursor here")
  nmap("<C-q>", "Q", "Multicursor on each line", "x")

  nmap("<leader>mm", "Q", "Toggle cursor here")
  nmap("<leader>mm", "Q", "Cursor on each line", "x")
  nmap("<leader>mx", "2Q", "Remove cursor here")
  nmap("<leader>mc", M.clear, "Clear cursors")
  nmap("<leader>mj", M.line(1), "Cursor here, move down")
  nmap("<leader>mk", M.line(-1), "Cursor here, move up")
  nmap("<leader>mn", M.match(1), "Cursor here, next match")
  nmap("<leader>mN", M.match(-1), "Cursor here, previous match")
  nmap("<leader>ms", "n", "Skip to next match")
  nmap("<leader>mS", "N", "Skip to previous match")
  nmap("<leader>mA", "zq*", "Cursors on every match of word")
  nmap("<leader>mA", "zq*", "Cursors on every match in selection", "x")
  nmap("<leader>mw", "zqw", "Cursors on every word in selection", "x")
  nmap("<leader>m]", "]C", "Next cursor")
  nmap("<leader>m[", "[C", "Previous cursor")
  nmap("<leader>mv", "gQ", "Restore last cursors")
  nmap("<leader>mf", "q=", "Toggle follow (motions move all cursors)")
  nmap("<leader>m+", "g<C-a>", "Number the cursors 1, 2, 3...")

  vim.schedule(M.wrap_esc)
end

return M

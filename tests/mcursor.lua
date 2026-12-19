-- Run: nvim --headless '+luafile tests/mcursor.lua'   (exits by itself; no '+qa!')
-- Keymaps for native multicursor (lua/mcursor), with the full config so <Esc> wraps LazyVim's.
-- Native cascades run from the main loop, so each step sends real input and checks afterwards.
local mc = require("mcursor")
local api = vim.api

local function cursors()
  local out = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(0, mc.ns, 0, -1, {})) do
    out[#out + 1] = { m[2] + 1, m[3] }
  end
  return out
end

local function lines()
  return api.nvim_buf_get_lines(0, 0, -1, false)
end

local function reset(text)
  mc.clear()
  vim.cmd("silent! enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, text)
  api.nvim_win_set_cursor(0, { 1, 0 })
end

local function show(v)
  return vim.inspect(v)
end

local function check(cond, msg)
  if not cond then
    error(msg, 2)
  end
end

local function fail(err)
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd("cquit 1")
end

-- Each step: { setup = fn?, keys = "...", check = fn }.
local steps = {
  {
    setup = function()
      reset({ "one", "two", "three" })
    end,
    keys = "<C-q>",
    check = function()
      check(show(cursors()) == show({ { 1, 0 } }), "<C-q> adds: " .. show(cursors()))
    end,
  },
  {
    keys = "<C-q>",
    check = function()
      check(#cursors() == 0, "<C-q> again removes")
    end,
  },
  {
    keys = "<C-q>jl<C-q>j",
    check = function()
      check(show(cursors()) == show({ { 1, 0 }, { 2, 1 } }), "Drop, move, drop: " .. show(cursors()))
    end,
  },
  {
    keys = "x",
    check = function()
      check(show(lines()) == show({ "ne", "to", "tree" }), "x at every cursor and the main one: " .. show(lines()))
    end,
  },
  {
    keys = "iAB<Esc>",
    check = function()
      check(show(lines()) == show({ "ABne", "tABo", "tABree" }), "Insert mode types at every cursor: " .. show(lines()))
    end,
  },
  {
    keys = "<Esc>",
    check = function()
      check(#cursors() == 0, "<Esc> clears cursors")
      vim.fn.setreg("/", "t")
      vim.o.hlsearch = true
      vim.cmd("let v:hlsearch = 1")
    end,
  },
  {
    keys = "<Esc>",
    check = function()
      check(vim.v.hlsearch == 0, "<Esc> without cursors keeps LazyVim's clear-hlsearch")
    end,
  },
  {
    setup = function()
      reset({ "aa", "bb", "cc", "dd" })
    end,
    keys = "Vjj<C-q>",
    check = function()
      check(#cursors() >= 2, "Visual <C-q> puts a cursor on each line: " .. show(cursors()))
    end,
  },
  {
    setup = function()
      reset({ "aa", "bb", "cc", "dd" })
    end,
    keys = "2<Space>mj",
    check = function()
      check(show(cursors()) == show({ { 1, 0 } }), "2<leader>mj leaves a cursor: " .. show(cursors()))
      check(api.nvim_win_get_cursor(0)[1] == 3, "...and moves down 2")
    end,
  },
  {
    setup = function()
      reset({ "foo x", "foo y", "bar", "foo z" })
    end,
    keys = "<Space>mn<Space>mn",
    check = function()
      check(show(cursors()) == show({ { 1, 0 }, { 2, 0 } }), "<leader>mn twice: " .. show(cursors()))
      check(api.nvim_win_get_cursor(0)[1] == 4, "Main cursor on the third foo")
    end,
  },
  {
    keys = "ciwbaz<Esc>",
    check = function()
      check(show(lines()) == show({ "baz x", "baz y", "bar", "baz z" }), "ciw at every match: " .. show(lines()))
    end,
  },
  {
    setup = function()
      reset({ "foo x", "foo y", "bar", "foo z" })
    end,
    keys = "<Space>mA",
    check = function()
      check(#cursors() >= 2, "<leader>mA: cursors on every match: " .. show(cursors()))
    end,
  },
}

local function run(i)
  if i > #steps then
    vim.cmd("qa!")
    return
  end
  local step = steps[i]
  local ok, err = pcall(function()
    if step.setup then
      step.setup()
    end
  end)
  if not ok then
    return fail(("step %d setup: %s"):format(i, err))
  end
  api.nvim_input(vim.keycode(step.keys))
  vim.defer_fn(function()
    local passed, msg = pcall(step.check)
    if not passed then
      return fail(("step %d (%s): %s"):format(i, step.keys, msg))
    end
    run(i + 1)
  end, 150)
end

vim.defer_fn(function()
  fail("timed out")
end, 20000)

-- LazyVim's keymaps load on VeryLazy; then ours, with <Esc> wrapped on the next tick.
api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
require("lazy").load({ plugins = { "mcursor" } })
vim.defer_fn(function()
  local esc = vim.fn.maparg("<Esc>", "n", false, true)
  if not (esc.desc or ""):find("Clear multicursors") then
    return fail("<Esc> is not wrapped: " .. show(esc.desc))
  end
  run(1)
end, 200)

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

local c = require("groove.palette")
local function phase_bg()
  return api.nvim_get_hl(0, { name = "MCursor", link = false }).bg
end
local function hex(color)
  return tonumber(color:sub(2), 16)
end

local completion

-- Each step: { setup = fn?, keys = "...", check = fn }.
local steps = {
  {
    setup = function()
      reset({ "one", "two", "three" })
    end,
    keys = "<C-q>",
    check = function()
      check(show(cursors()) == show({ { 1, 0 } }), "<C-q> adds: " .. show(cursors()))
      check(mc.phase() == "place" and phase_bg() == hex(c.mc_waiting), "Placing, silver")
    end,
  },
  {
    keys = "<C-q>",
    check = function()
      check(#cursors() == 0 and mc.phase() == nil, "<C-q> again removes")
    end,
  },
  {
    keys = "<C-q>jl<C-q>j",
    check = function()
      check(show(cursors()) == show({ { 1, 0 }, { 2, 1 } }), "Main cursor moves alone while placing: " .. show(cursors()))
    end,
  },
  {
    keys = "x",
    check = function()
      check(show(lines()) == show({ "ne", "to", "tree" }), "x at every cursor and the main one: " .. show(lines()))
      check(mc.phase() == "edit" and phase_bg() == hex(c.mc_active), "First edit: editing, white")
    end,
  },
  {
    keys = "l",
    check = function()
      check(show(cursors()) == show({ { 1, 1 }, { 2, 1 } }), "Editing: motions move every cursor (a failing l stays): " .. show(cursors()))
    end,
  },
  {
    keys = "iAB<Esc>",
    check = function()
      check(show(lines()) == show({ "nABe", "tABo", "trABee" }), "Insert mode types at every cursor: " .. show(lines()))
    end,
  },
  {
    setup = function()
      reset({ "aa", "bb" })
    end,
    keys = "<C-q>ji",
    check = function()
      check(api.nvim_get_mode().mode == "i" and mc.phase() == "edit", "Entering Insert mode is the first edit")
    end,
  },
  {
    keys = "X<Esc><Esc>",
    check = function()
      check(show(lines()) == show({ "Xaa", "Xbb" }) and #cursors() == 0, "Typed at both, then cleared: " .. show(lines()))
    end,
  },
  {
    -- Back into an editing session for the <Esc> steps below.
    setup = function()
      reset({ "one", "two", "three" })
    end,
    keys = "<C-q>j<C-q>jx",
    check = function()
      check(mc.phase() == "edit", "Editing again")
    end,
  },
  {
    keys = "<Esc>",
    check = function()
      check(#cursors() == 0, "<Esc> while editing clears cursors")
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
      reset({ "aa", "bb", "cc" })
    end,
    keys = "<C-q>j<Esc>",
    check = function()
      check(#cursors() == 1 and mc.phase() == "edit", "<Esc> while placing: switch to editing, keep cursors: " .. show(cursors()) .. " phase=" .. tostring(mc.phase()) .. " follow=" .. tostring(vim.bo.follow))
    end,
  },
  {
    keys = "<Esc>",
    check = function()
      check(#cursors() == 0, "...and <Esc> again clears")
    end,
  },
  {
    setup = function()
      reset({ "aa", "bb", "cc", "dd" })
    end,
    keys = "Vjj<C-q>",
    check = function()
      check(#cursors() >= 2, "Visual <C-q> puts a cursor on each line: " .. show(cursors()))
      check(mc.phase() == "place", "...and places: phase=" .. tostring(mc.phase()) .. " mode=" .. api.nvim_get_mode().mode .. " cursors=" .. show(cursors()))
    end,
  },
  {
    setup = function()
      reset({ "foo x", "foo y", "bar", "foo z", "foo w" })
    end,
    keys = "<C-n><C-n><C-x>",
    check = function()
      check(show(cursors()) == show({ { 1, 0 }, { 2, 0 } }), "<C-n> keeps matches: " .. show(cursors()))
      check(api.nvim_win_get_cursor(0)[1] == 5, "<C-x> skipped the third foo")
    end,
  },
  {
    keys = "ciwbaz<Esc>",
    check = function()
      check(
        show(lines()) == show({ "baz x", "baz y", "bar", "foo z", "baz w" }),
        "ciw at the kept matches: " .. show(lines())
      )
    end,
  },
  {
    setup = function()
      reset({ "foo();", "bar();", "baz();" })
      api.nvim_win_set_cursor(0, { 1, 5 })
    end,
    keys = "<C-n>",
    check = function()
      check(show(cursors()) == show({ { 1, 3 } }), "<C-n> at $ on punctuation keeps '();': " .. show(cursors()))
      check(show(api.nvim_win_get_cursor(0)) == show({ 2, 3 }), "...and moves to the next '();'")
    end,
  },
  {
    setup = function()
      reset({ "foobar x", "foobaz y", "foobar z" })
      vim.fn.setreg("/", "oba")
      vim.v.hlsearch = 1
      api.nvim_win_set_cursor(0, { 1, 3 })
    end,
    keys = "<C-n>",
    check = function()
      check(show(cursors()) == show({ { 1, 2 } }), "<C-n> on a /search match keeps it: " .. show(cursors()))
      check(show(api.nvim_win_get_cursor(0)) == show({ 2, 2 }), "...and follows the search, not the word")
    end,
  },
  {
    setup = function()
      reset({ "unique word", "other" })
    end,
    keys = "<C-n>",
    check = function()
      check(#cursors() == 0, "<C-n> without another match adds nothing: " .. show(cursors()))
    end,
  },
  {
    setup = function()
      reset({ "x-ab-1", "y-ab-2", "ab" })
      api.nvim_win_set_cursor(0, { 1, 2 })
    end,
    keys = "vl<C-n>",
    check = function()
      check(show(cursors()) == show({ { 1, 2 } }), "Visual <C-n> keeps the selection's start: " .. show(cursors()))
      check(show(api.nvim_win_get_cursor(0)) == show({ 2, 2 }), "...and jumps to the next 'ab'")
    end,
  },
  {
    setup = function()
      reset({ "x-ab-1", "y-ab-2", "ab" })
      api.nvim_win_set_cursor(0, { 1, 2 })
    end,
    keys = "vl<C-n>iZ<Esc>",
    check = function()
      check(show(lines()) == show({ "x-Zab-1", "y-Zab-2", "ab" }), "Visual match then immediate insert: " .. show(lines()))
    end,
  },
  {
    setup = function()
      reset({ "  foo", "  foo" })
    end,
    keys = "<C-n>",
    check = function()
      check(#cursors() == 0, "No match on indentation: " .. show(cursors()))
    end,
  },
  {
    setup = function()
      reset({ "foo x", "foo y", "bar", "foo z" })
      vim.fn.setreg("/", "foo")
    end,
    keys = "<Space>m/",
    check = function()
      check(#cursors() >= 2, "<leader>m/: cursors on every search match: " .. show(cursors()))
      check(mc.phase() == "place", "...placing")
    end,
  },
  {
    setup = function()
      reset({ "", "", "zebraOne zebraTwo" })
    end,
    keys = "<C-q>jizebr",
    check = function()
      check(require("blink.cmp").is_visible(), "Buffer completions visible")
    end,
  },
  {
    keys = "<C-n>",
    check = function()
      completion = require("blink.cmp").get_selected_item().label
      check(completion == "zebraOne" or completion == "zebraTwo", "Selected buffer completion: " .. completion)
      check(lines()[1] == "zebr" and lines()[2] == "zebr", "No preview while selecting: " .. show(lines()))
    end,
  },
  {
    keys = "<C-y>",
    check = function()
      check(lines()[1] == completion and lines()[2] == completion, "Accepted exactly once: " .. show(lines()))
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
  if not (esc.desc or ""):find("Multicursor: place", 1, true) then
    return fail("<Esc> is not wrapped: " .. show(esc.desc))
  end
  run(1)
end, 200)

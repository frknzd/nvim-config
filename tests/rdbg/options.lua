local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Options = H.load("rdbg.options")
  local defaults = {
    wide_columns = 160,
    wide_lines = 38,
    standard_columns = 100,
    standard_lines = 28,
    compact_lines = 16,
    min_width = 26,
    min_height = 5,
    rail = 0.24,
    lower = 0.30,
    source = 0.6,
  }
  H.eq(defaults, Options.layout())
  H.eq(defaults, Options.layout({ rail = 0.5 }), "only nested layout options apply")

  local overrides = { min_width = 32, source = 0.7 }
  local layout = Options.layout({ layout = overrides })
  local expected = vim.deepcopy(defaults)
  expected.min_width, expected.source = 32, 0.7
  H.eq(expected, layout)
  layout.source = 0.1
  H.eq({ min_width = 32, source = 0.7 }, overrides, "caller options unchanged")
  H.eq(defaults, Options.layout(), "fresh defaults")

  -- The merge requires a table but does not validate individual fields.
  H.eq(false, pcall(Options.layout, { layout = 42 }))
  H.eq(defaults, Options.layout({ layout = false }))
  local unchecked = Options.layout({ layout = { rail = -1, min_height = "short", extra = true } })
  H.eq(-1, unchecked.rail)
  H.eq("short", unchecked.min_height)
  H.eq(true, unchecked.extra)
end)

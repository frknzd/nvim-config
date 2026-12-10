-- Run from the config directory: nvim --headless --clean -l tests/clojure-completion.lua
package.path = "./lua/?.lua;" .. package.path
local cc = require("config.clojure_completion")

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/src/demo", "p")
local function source(name, lines)
  local path = dir .. "/src/demo/" .. name
  vim.fn.writefile(lines, path)
  return vim.uri_from_fname(path)
end

local ok, err = xpcall(function()
  -- compatible(from, target): CLJ files can't use CLJS-only vars; everything else may.
  assert(cc.compatible("a.clj", "b.clj") and cc.compatible("a.cljs", "b.clj") and cc.compatible("a.cljs", "b.cljc"))
  assert(not cc.compatible("a.clj", "b.cljs"), "CLJS-only vars are hidden in CLJ files")

  local util = source("util.clj", {
    "(ns demo.util)",
    "(defn helper [x] x)",
    "(defn- help-secret [x] x)",
    "(def ^:private help-hidden 1)",
    '(def help-text "")',
  })
  local ui = source("ui.cljs", { "(ns demo.ui)", "(defn helper-ui [] nil)" })
  local here = vim.uri_from_fname(dir .. "/src/demo/core.clj")

  -- filter(): drop CLJS-only targets, show the namespace, remove duplicates.
  local function item(label, uri, extra)
    return vim.tbl_extend("force", {
      label = label,
      kind = 3,
      data = { unresolved = { { "documentation", { uri = uri } } } },
    }, extra or {})
  end
  local filtered = cc.filter({ item("helper", util), item("helper", util), item("helper-ui", ui) }, here)
  assert(#filtered == 1, "Duplicates and CLJS-only items are removed: " .. #filtered)
  assert(filtered[1].labelDetails.description == "demo.util", "Namespace is read from the target file")

  local aliased = cc.filter({
    { label = "join", kind = 3, data = { unresolved = { { "alias", { ["ns-to-add"] = "clojure.string" } } } } },
  }, here)
  assert(aliased[1].labelDetails.description == "clojure.string", "Alias namespace wins")

  -- discovery(): public vars from not-yet-required namespaces, matching the prefix.
  local function symbol(name, kind, line, uri)
    return {
      name = name,
      kind = kind,
      location = { uri = uri or util, range = { start = { line = line }, ["end"] = { line = line } } },
    }
  end
  local range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 3 } }
  local found = cc.discovery({
    symbol("helper", 12, 1),
    symbol("help-secret", 12, 2), -- defn-
    symbol("help-hidden", 13, 3), -- ^:private
    symbol("help-text", 13, 4),
    symbol("other", 12, 1), -- prefix mismatch
    symbol("helper-ui", 12, 1, ui), -- CLJS-only
  }, here, "hel", range)
  local labels = vim.tbl_map(function(i)
    return i.detail
  end, found)
  table.sort(labels)
  assert(vim.deep_equal(labels, { "demo.util/help-text", "demo.util/helper" }), vim.inspect(labels))
  local helper = vim.tbl_filter(function(i)
    return i.label == "helper"
  end, found)[1]
  assert(helper.kind == 3 and helper.textEdit.newText == "demo.util/helper", "Inserts the qualified name")
  assert(helper.data.unresolved[2][2]["ns-to-add"] == "demo.util", "Lets clojure-lsp add the :require")
end, debug.traceback)

vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  os.exit(1)
end
print("PASS clojure completion")

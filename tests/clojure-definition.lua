-- Run from the config directory: nvim --headless --clean -l tests/clojure-definition.lua
package.path = "./lua/?.lua;" .. package.path
local cd = require("config.clojure_definition")
require("config.jar_uri").setup()

local root = assert(vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/") or "/tmp")) .. "/cdef" .. vim.uv.getpid()
local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
  vim.fn.writefile(lines, root .. "/" .. path)
  return root .. "/" .. path
end
local function jar(version, lines)
  local dir = "m2/org/demo/lib/" .. version
  write(dir .. "/x/demo/core.clj", lines)
  vim.system({ "zip", "-q", "-r", "lib-" .. version .. ".jar", "demo" }, { cwd = root .. "/" .. dir .. "/x" }):wait()
  vim.fn.rename(
    root .. "/" .. dir .. "/x/lib-" .. version .. ".jar",
    root .. "/" .. dir .. "/lib-" .. version .. ".jar"
  )
  return root .. "/" .. dir .. "/lib-" .. version .. ".jar"
end

local ok, err = xpcall(function()
  -- Module classpaths come from `:project-specs`, innermost module wins.
  write(".lsp/config.edn", {
    '{:source-paths ["a/src"] ; :project-specs in a comment is ignored',
    ' :project-specs [{:project-path "a/project.clj" :classpath-cmd ["sh" "-c" "echo a"]}',
    '                 {:project-path "a/sub/project.clj" :classpath-cmd ["echo" "sub"]}]}',
  })
  local specs = cd.project_specs(root)
  assert(#specs == 2 and specs[1].dir == root .. "/a" and specs[1].cmd[3] == "echo a", "Parse project specs")
  assert(cd.module_for(root, root .. "/a/sub/src/x.clj").dir == root .. "/a/sub", "Innermost module")
  assert(cd.module_for(root, root .. "/b/x.clj") == nil, "Files outside modules have no module")

  local old = jar("1.0", { "(ns demo.core)", "(defn helper [])", "(defn ^:private target [x] x)" })
  local new = jar("2.0", { "(ns demo.core)", ";; moved", "(defn helper [])", "", "(defn ^:private target [x] x)" })
  local cp = cd.parse_classpath("/p/src:" .. new .. ":/p/other.jar\n")
  assert(cp[root .. "/m2/org/demo/lib"] == new, "Classpath maps artifact dir to jar")

  -- Wait for the background classpath resolution, then remap a definition.
  write("a/project.clj", {})
  local module = { dir = root .. "/a", cmd = { "echo", "/p/src:" .. new } }
  cd.prefetch(root, module)
  assert(
    vim.wait(5000, function()
      return cd.classpath(module.dir) ~= nil
    end, 20),
    "Classpath resolves in the background"
  )
  local function location(uri, line, s, e)
    return { uri = uri, range = { start = { line = line, character = s }, ["end"] = { line = line, character = e } } }
  end
  local source = vim.uri_from_fname(root .. "/a/src/app.clj")
  local result = location("zipfile://" .. old .. "::demo/core.clj", 2, 16, 22)
  cd.fix_result(result, root, source)
  assert(result.uri == "zipfile://" .. new .. "::demo/core.clj", "Remap to the module's jar version: " .. result.uri)
  assert(result.range.start.line == 4 and result.range.start.character == 16, "Relocate the definition line")

  -- From inside a jar, stay in that jar's version even without a module.
  local inner = location("zipfile://" .. new .. "::demo/core.clj", 2, 6, 12)
  cd.fix_result(inner, nil, "zipfile://" .. old .. "::demo/core.clj")
  assert(inner.uri == "zipfile://" .. old .. "::demo/core.clj" and inner.range.start.line == 1, "Stay in source jar")

  -- Unknown artifacts and project files are left alone.
  local plain = location(source, 3, 1, 2)
  cd.fix_result(plain, root, source)
  assert(plain.uri == source and plain.range.start.line == 3, "Project targets unchanged")

  assert(cd.relocate({ "(defn a [])", "(defn b [])" }, "(defn  b [])", "b", 0) == 1, "Fallback to def by name")

  -- Java classes: clj-kondo has no position, jump to the declaration.
  local java = write("Demo.java", {
    "/*",
    " * The class Demo is documented here.",
    " */",
    "package demo;",
    "import java.util.List;",
    "public final class Demo<T> implements Runnable {",
    "}",
  })
  local link = {
    targetUri = vim.uri_from_fname(java),
    targetRange = location("", 0, 0, 0).range,
    targetSelectionRange = location("", 0, 0, 0).range,
  }
  cd.fix_result({ link }, root, source)
  assert(
    link.targetSelectionRange.start.line == 5 and link.targetSelectionRange.start.character == 19,
    "Java class declaration"
  )
  local iface = { "@interface Other {}", "public interface Demo {" }
  assert(select(1, cd.java_declaration(iface, "Demo")) == 1, "Java interface declaration")
end, debug.traceback)

vim.fn.delete(root, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  os.exit(1)
end
print("PASS clojure definition")

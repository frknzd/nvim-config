-- Fixes for clojure-lsp definition targets outside the project.
--
-- 1. Library version. One server spans a monorepo whose modules depend on
--    different versions of the same artifact; clojure-lsp returns whichever
--    analyzed copy happens to be last. Each target jar is swapped for the
--    version on the classpath of the module the request came from, using the
--    same `:project-specs` `:classpath-cmd` that clojure-lsp runs.
-- 2. Java classes. clj-kondo records class definitions without a position, so
--    the target is line 1; point at the class declaration instead.
local M = {}

local jar_uri = require("config.jar_uri")

local projects = {} ---@type table<string, {dir: string, cmd: string[]}[]> root -> project specs
local classpaths = {} ---@type table<string, table<string, string>|false> module dir -> artifact dir -> jar
local jar_modules = {} ---@type table<string, string> jar buffer URI -> module dir it was opened from

---@param root string
function M.project_specs(root)
  if projects[root] then
    return projects[root]
  end
  local specs = {}
  local ok, lines = pcall(vim.fn.readfile, root .. "/.lsp/config.edn")
  local edn = ok and table.concat(lines, "\n"):gsub(";[^\n]*", "") or ""
  local list = edn:match(":project%-specs%s*(%b[])")
  for spec in (list or ""):gmatch("%b{}") do
    local path = spec:match(':project%-path%s*"([^"]+)"')
    local cmd = {}
    for arg in (spec:match(":classpath%-cmd%s*(%b[])") or ""):gmatch('"([^"]*)"') do
      cmd[#cmd + 1] = arg
    end
    if path and #cmd > 0 then
      specs[#specs + 1] = { dir = vim.fs.joinpath(root, vim.fs.dirname(path)), cmd = cmd }
    end
  end
  projects[root] = specs
  return specs
end

---@return {dir: string, cmd: string[]}? spec of the innermost module containing `path`
function M.module_for(root, path)
  local best
  for _, spec in ipairs(M.project_specs(root)) do
    if vim.startswith(path, spec.dir .. "/") and (not best or #spec.dir > #best.dir) then
      best = spec
    end
  end
  return best
end

--- Maven layout: <repo>/<group>/<artifact>/<version>/<artifact>-<version>.jar.
local function artifact_dir(jar)
  return vim.fs.dirname(vim.fs.dirname(jar))
end

---@param classpath string
---@return table<string, string> artifact dir -> jar
function M.parse_classpath(classpath)
  local jars = {}
  for entry in vim.trim(classpath):gmatch("[^:]+") do
    if entry:match("%.jar$") then
      jars[artifact_dir(entry)] = jars[artifact_dir(entry)] or entry
    end
  end
  return jars
end

--- Resolve a module's classpath in the background (once per session).
function M.prefetch(root, spec)
  if not spec or classpaths[spec.dir] ~= nil then
    return
  end
  classpaths[spec.dir] = false
  local ok = pcall(vim.system, spec.cmd, { cwd = root, text = true }, function(result)
    if result.code == 0 and result.stdout ~= "" then
      classpaths[spec.dir] = M.parse_classpath(result.stdout:match("([^\n]+)\n*$") or "")
    else
      classpaths[spec.dir] = nil -- retry on the next attach
    end
  end)
  if not ok then
    classpaths[spec.dir] = nil
  end
end

---@return table<string, string>? resolved classpath jars of a module
function M.classpath(dir)
  return classpaths[dir] or nil
end

local function read_lines(uri)
  local jar, entry = jar_uri.parse(uri)
  if jar then
    local result = vim.system({ "unzip", "-p", jar, entry }, { text = true }):wait()
    return result.code == 0 and vim.split(result.stdout, "\n", { plain = true }) or nil
  end
  local ok, lines = pcall(vim.fn.readfile, vim.uri_to_fname(uri))
  return ok and lines or nil
end

--- Line in `lines` that best matches `old_line` (exact text, else a def of
--- `name`), nearest to `near`.
function M.relocate(lines, old_line, name, near)
  local function nearest(match)
    local best
    for i, line in ipairs(lines) do
      if match(line) and (not best or math.abs(i - 1 - near) < math.abs(best - near)) then
        best = i - 1
      end
    end
    return best
  end
  local word = name and "%f[%w%-%*%?!<>=_]" .. vim.pesc(name) .. "%f[^%w%-%*%?!<>=_]"
  return nearest(function(line)
    return line == old_line
  end) or word and nearest(function(line)
    return line:match("^%s*%(%S*def") and line:match(word)
  end)
end

local function remap_version(location, module, source_uri)
  local uri_key = location.targetUri and "targetUri" or "uri"
  local jar, entry = jar_uri.parse(location[uri_key])
  if not jar then
    return
  end
  local wanted
  local source_jar = jar_uri.parse(source_uri)
  if source_jar and artifact_dir(source_jar) == artifact_dir(jar) then
    wanted = source_jar -- stay within the jar being read
  elseif module and classpaths[module] then
    wanted = classpaths[module][artifact_dir(jar)]
  end
  local new_uri = wanted and wanted ~= jar and ("zipfile://" .. wanted .. "::" .. entry)
  local new_lines = new_uri and read_lines(new_uri)
  if not new_lines then
    if module then
      jar_modules[location[uri_key]] = module
    end
    return
  end

  local range = location.targetSelectionRange or location.range
  local old_lines = read_lines(location[uri_key]) or {}
  local old_line = old_lines[range.start.line + 1] or ""
  local name = range.start.line == range["end"].line and old_line:sub(range.start.character + 1, range["end"].character)
  local line = M.relocate(new_lines, old_line, name ~= "" and name or nil, range.start.line) or 0
  local col = name and name ~= "" and (new_lines[line + 1] or ""):find(name, 1, true)
  local new_range = col
      and { start = { line = line, character = col - 1 }, ["end"] = { line = line, character = col - 1 + #name } }
    or { start = { line = line, character = 0 }, ["end"] = { line = line, character = 0 } }

  location[uri_key] = new_uri
  for _, key in ipairs({ "range", "targetRange", "targetSelectionRange" }) do
    if location[key] then
      location[key] = vim.deepcopy(new_range)
    end
  end
  if module then
    jar_modules[new_uri] = module
  end
end

--- Point a Java class target at its declaration instead of line 1.
function M.java_declaration(lines, class)
  for i, line in ipairs(lines) do
    for _, kind in ipairs({ "class", "interface", "enum", "record", "@interface" }) do
      local col = line:find("%f[%w@]" .. vim.pesc(kind) .. "%s+" .. vim.pesc(class) .. "%f[^%w_$]")
      if col and not line:match("^%s*[/%*]") then
        local name_col = line:find(class, col + #kind, true)
        return i - 1, name_col - 1
      end
    end
  end
end

local function fix_java(location)
  local uri_key = location.targetUri and "targetUri" or "uri"
  local uri = location[uri_key]
  local range = location.targetSelectionRange or location.range
  if not uri:match("%.java$") or range.start.line ~= 0 then
    return
  end
  local lines = read_lines(uri)
  local class = uri:match("([^/]+)%.java$")
  local line, col = M.java_declaration(lines or {}, class)
  if line then
    local new_range = { start = { line = line, character = col }, ["end"] = { line = line, character = col + #class } }
    for _, key in ipairs({ "range", "targetRange", "targetSelectionRange" }) do
      if location[key] then
        location[key] = vim.deepcopy(new_range)
      end
    end
  end
end

--- Rewrite a definition result in place for a request made from `source_uri`.
function M.fix_result(result, root, source_uri)
  if type(result) ~= "table" then
    return result
  end
  local module = jar_modules[source_uri]
  if not module and root and vim.startswith(source_uri, "file://") then
    local spec = M.module_for(root, vim.uri_to_fname(source_uri))
    module = spec and spec.dir
  end
  local locations = (result.uri or result.targetUri) and { result } or result
  for _, location in ipairs(locations) do
    pcall(remap_version, location, module, source_uri)
    pcall(fix_java, location)
  end
  return result
end

local methods = { ["textDocument/definition"] = true, ["textDocument/declaration"] = true }

function M.attach(client, bufnr)
  local root = client.root_dir
  local name = bufnr and vim.api.nvim_buf_get_name(bufnr) or ""
  if root and name ~= "" and not jar_uri.is_jar_uri(name) then
    M.prefetch(root, M.module_for(root, name))
  end
  if client._clojure_definition then
    return
  end
  client._clojure_definition = true
  local request = client.request
  client.request = function(self, method, params, handler, req_bufnr)
    if not methods[method] or not handler or not (params and params.textDocument) then
      return request(self, method, params, handler, req_bufnr)
    end
    local source_uri = params.textDocument.uri
    return request(self, method, params, function(err, result, ...)
      if not err then
        result = M.fix_result(result, root, source_uri)
      end
      return handler(err, result, ...)
    end, req_bufnr)
  end
end

return M

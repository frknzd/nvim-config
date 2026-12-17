-- Rust customizations on top of LazyVim's `lang.rust` extra (rustaceanvim + crates.nvim).
-- Format-on-save stays off globally (`vim.g.autoformat = false`); format manually with `<leader>cf` (rustfmt).

-- rustaceanvim's default `termopen` executor, but in a right-hand split (like the other panels).
-- Runs from <leader>cT (runnables) and the crate-level test commands; <Esc> or q closes it.
local right_term_buf ---@type integer|nil
local right_executor = {
  execute_command = function(command, args, cwd, opts)
    local shell = require("rustaceanvim.shell")
    local cmds = {}
    if cwd then
      cmds[#cmds + 1] = shell.make_cd_command(cwd)
    end
    cmds[#cmds + 1] = shell.make_command_from_args(command, args)

    if right_term_buf and vim.api.nvim_buf_is_valid(right_term_buf) then
      vim.api.nvim_buf_delete(right_term_buf, { force = true })
    end
    local buf = vim.api.nvim_create_buf(false, true)
    right_term_buf = buf
    vim.api.nvim_open_win(buf, true, {
      split = "right",
      win = -1, -- top-level split: full height at the far right
      width = math.max(60, math.floor(vim.o.columns * 0.38)),
    })
    for _, key in ipairs({ "<Esc>", "q" }) do
      vim.keymap.set("n", key, "<cmd>close<cr>", { buffer = buf, nowait = true })
    end
    vim.fn.jobstart(shell.chain_commands(cmds), { term = true, env = opts and opts.env })
  end,
}

return {
  {
    "mrcjkb/rustaceanvim",
    opts = function(_, opts)
      opts.tools = vim.tbl_deep_extend("force", opts.tools or {}, {
        float_win_config = {
          border = "rounded",
        },
      })
      opts.tools.executor = right_executor
      opts.tools.crate_test_executor = right_executor
      -- rustaceanvim only picks neotest if it is already loaded; otherwise it falls back to termopen.
      if not package.loaded["rustaceanvim.neotest"] then
        opts.tools.test_executor = right_executor
      end

      opts.server = opts.server or {}
      opts.server.default_settings = vim.tbl_deep_extend("force", opts.server.default_settings or {}, {
        ["rust-analyzer"] = {
          check = {
            command = "clippy",
            extraArgs = { "--no-deps" },
          },
          cargo = {
            allFeatures = true,
            loadOutDirsFromCheck = true,
            buildScripts = {
              enable = true,
            },
          },
        },
      })

      local prev_on_attach = opts.server.on_attach
      opts.server.on_attach = function(client, bufnr)
        if prev_on_attach then
          prev_on_attach(client, bufnr)
        end

        local function map(lhs, rhs, desc)
          vim.keymap.set("n", lhs, rhs, { desc = desc, buffer = bufnr })
        end

        map("<leader>cD", function()
          vim.cmd.RustLsp("renderDiagnostic")
        end, "Render Rust Diagnostic")
        map("<leader>cE", function()
          vim.cmd.RustLsp("explainError")
        end, "Explain Rust Error")
        map("<leader>cM", function()
          vim.cmd.RustLsp("expandMacro")
        end, "Expand Macro")
        map("<leader>cO", function()
          vim.cmd.RustLsp("openCargo")
        end, "Open Cargo.toml")
        map("<leader>cP", function()
          vim.cmd.RustLsp("parentModule")
        end, "Parent Module")
        map("<leader>cT", function()
          vim.cmd.RustLsp("runnables")
        end, "Rust Runnables")
      end
    end,
  },

  -- RustOwl: ownership/lifetime underlines after the cursor rests on a variable (colours in
  -- colors/groove.lua). The server binary comes from the upstream installer in ~/.rustowl
  -- (update: `curl -L https://raw.githubusercontent.com/cordx56/rustowl/refs/heads/main/scripts/installer | sh`).
  {
    "cordx56/rustowl",
    version = "*",
    lazy = false, -- only an ftplugin; the LSP client attaches to Rust buffers by itself
    opts = function()
      local bin = vim.fn.exepath("rustowl")
      return {
        -- Upstream `auto_enable` re-creates one augroup per LspAttach, so only the newest Rust
        -- buffer would get hints; hover is enabled globally in `config` instead.
        auto_enable = false,
        idle_time = 500,
        client = {
          -- GUI launches may lack ~/.rustowl on PATH (it is added in ~/.zshenv).
          cmd = { bin ~= "" and bin or vim.fn.expand("~/.rustowl/rustowl") },
        },
      }
    end,
    config = function(_, opts)
      local owl = require("rustowl")
      owl.setup(opts)

      local wanted = true
      local function is_rustowl(client)
        return client and client.name == "rustowl"
      end

      vim.api.nvim_create_autocmd("LspAttach", {
        group = vim.api.nvim_create_augroup("rustowl_hover", { clear = true }),
        callback = function(ev)
          if wanted and not owl.is_enabled() and is_rustowl(vim.lsp.get_client_by_id(ev.data.client_id)) then
            owl.enable() -- no bufnr: applies to every buffer with a rustowl client
          end
        end,
      })

      Snacks.toggle({
        name = "RustOwl Ownership Hints",
        get = function()
          return wanted
        end,
        set = function(on)
          wanted = on
          if not on then
            owl.disable()
            for _, client in ipairs(require("rustowl.lsp").get_rustowl_clients()) do
              for buf in pairs(client.attached_buffers) do
                require("rustowl.highlight").disable(buf)
              end
            end
          elseif #require("rustowl.lsp").get_rustowl_clients() > 0 then
            owl.enable() -- otherwise LspAttach enables it on the next Rust buffer
          end
        end,
      }):map("<leader>uo")
    end,
  },

  {
    "Saecki/crates.nvim",
    opts = {
      popup = {
        border = "rounded",
      },
    },
  },
}

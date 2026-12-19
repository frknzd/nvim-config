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
          border = require("config.popup").border(),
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

  {
    "Saecki/crates.nvim",
    opts = {
      popup = {
        border = require("config.popup").border(),
      },
    },
  },
}

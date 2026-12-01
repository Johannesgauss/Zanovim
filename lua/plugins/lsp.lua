return {
  -- Mason for managing LSP servers, linters, formatters
  {
    "williamboman/mason.nvim",
    cmd = { "Mason", "MasonInstall", "MasonUpdate", "MasonUninstall", "MasonLog" },
    event = { "BufReadPre", "BufNewFile" },
    config = function()
      require("mason").setup({
        ui = {
          icons = {
            package_installed = "✓",
            package_pending = "➜",
            package_uninstalled = "✗"
          }
        }
      })
    end
  },

  -- mason-lspconfig bridges mason and lspconfig
  {
    "williamboman/mason-lspconfig.nvim",
    event = { "BufReadPre", "BufNewFile" },
    dependencies = { "williamboman/mason.nvim" },
    config = function()
        require("mason-lspconfig").setup({
            ensure_installed = { "ts_ls", "clangd", "lua_ls", "pyright", "rust_analyzer" },
            -- handlers = { -- Default configuration for all Mason-installed servers: function(server_name) require("lspconfig")[server_name].setup({}) end, },
        })
     end,
  },
  -- LSPConfig for configuring the LSP servers
  {
    "neovim/nvim-lspconfig",
    event = { "BufReadPre", "BufNewFile" },
    dependencies = {
      "williamboman/mason-lspconfig.nvim",
      "hrsh7th/cmp-nvim-lsp",
    },
    config = function()
      local cmp_nvim_lsp = require("cmp_nvim_lsp")

      -- Advertise nvim-cmp capabilities to LSP servers
      local capabilities = vim.tbl_deep_extend(
        "force",
        vim.lsp.protocol.make_client_capabilities(),
        cmp_nvim_lsp.default_capabilities()
      )

      -- Stabilize floating preview for signature help so it never flickers or oscillates while typing
      local util = require("vim.lsp.util")
      local orig_open_floating_preview = util.open_floating_preview
      util.open_floating_preview = function(contents, syntax, opts)
        opts = opts or {}
        if opts.focus_id == "textDocument/signatureHelp" then
          opts.close_events = { "InsertLeave", "BufLeave" }
          opts.anchor_bias = opts.anchor_bias or "above"
          local cur_buf = vim.api.nvim_get_current_buf()
          local existing_win = vim.b[cur_buf].lsp_floating_preview
          if existing_win and vim.api.nvim_win_is_valid(existing_win) then
            local ok, is_sig = pcall(vim.api.nvim_win_get_var, existing_win, "textDocument/signatureHelp")
            if ok and is_sig then
              opts._update_win = existing_win
              local width, height = util._make_floating_popup_size(contents, opts)
              pcall(vim.api.nvim_win_set_config, existing_win, {
                width = width,
                height = height,
              })
            end
          end
        end
        return orig_open_floating_preview(contents, syntax, opts)
      end

      local function is_real_file_buf(bufnr)
        if vim.bo[bufnr].buftype ~= "" then
          return false
        end
        local fname = vim.api.nvim_buf_get_name(bufnr)
        if fname == "" then
          return false
        end
        if fname:match("^[%w+.-]+://") and not fname:match("^file://") then
          return false
        end
        return true
      end

      -- Keymaps & behavior on LspAttach
      vim.api.nvim_create_autocmd("LspAttach", {
        group = vim.api.nvim_create_augroup("UserLspConfig", {}),
        callback = function(ev)
          local bufnr = ev.buf

          -- Enable inlay hints if supported by the client (only on real file buffers)
          local client = vim.lsp.get_client_by_id(ev.data.client_id)
          if is_real_file_buf(bufnr) and client and client:supports_method("textDocument/inlayHint", { bufnr = bufnr }) then
            vim.lsp.inlay_hint.enable(true, { bufnr = bufnr })
          end

          local function trigger_signature_help()
            local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/signatureHelp" })
            if #clients == 0 or vim.api.nvim_get_mode().mode:sub(1, 1) ~= "i" then
              return
            end

            local c = clients[1]
            local params = vim.lsp.util.make_position_params(0, c.offset_encoding)
            vim.lsp.buf_request(bufnr, "textDocument/signatureHelp", params, function(err, result)
              if err or not result or not result.signatures or #result.signatures == 0 then
                -- Closed or outside function call: dismiss the floating window cleanly
                local existing = vim.b[bufnr].lsp_floating_preview
                if existing and vim.api.nvim_win_is_valid(existing) then
                  local ok, is_sig = pcall(vim.api.nvim_win_get_var, existing, "textDocument/signatureHelp")
                  if ok and is_sig then
                    pcall(vim.api.nvim_win_close, existing, true)
                  end
                end
                return
              end

              -- Display or update the signature window smoothly
              if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
                vim.lsp.buf.signature_help({
                  focusable = false,
                  silent = true,
                  close_events = { "InsertLeave", "BufLeave" },
                  anchor_bias = "above",
                })
              end
            end)
          end

          -- Auto signature help when typing arguments in insert mode (smooth, non-oscillating)
          local sig_timer = nil
          vim.api.nvim_create_autocmd({ "TextChangedI", "CursorHoldI" }, {
            group = vim.api.nvim_create_augroup("LspAutoSig_" .. bufnr, { clear = true }),
            buffer = bufnr,
            callback = function()
              local col = vim.api.nvim_win_get_cursor(0)[2]
              local line = vim.api.nvim_get_current_line()
              local char = line:sub(col, col)

              -- Fast trigger on opening parenthesis or comma
              if char == "(" or char == "," then
                trigger_signature_help()
                return
              end

              -- Debounced update while typing parameters only if signature window is already open and valid
              local existing_win = vim.b[bufnr].lsp_floating_preview
              if existing_win and vim.api.nvim_win_is_valid(existing_win) then
                if sig_timer then
                  sig_timer:stop()
                end
                sig_timer = vim.defer_fn(function()
                  trigger_signature_help()
                end, 200)
              end
            end,
          })
        end,
      })

      -- Set default capabilities globally for all servers
      vim.lsp.config("*", {
        capabilities = capabilities,
      })

      -- Ensure global clangd config enables Doxygen hover parsing (clangd has no LSP/CLI flag for this)
      local function ensure_clangd_doxygen_config()
        local base = vim.env.XDG_CONFIG_HOME or vim.fs.joinpath(vim.env.HOME or "~", ".config")
        local config_path = vim.fs.joinpath(base, "clangd", "config.yaml")
        local lines = vim.fn.filereadable(config_path) == 1 and vim.fn.readfile(config_path) or {}
        for _, line in ipairs(lines) do
          if line:match("^%s*CommentFormat%s*:") then
            return
          end
        end
        pcall(vim.fn.mkdir, vim.fs.dirname(config_path), "p")
        local header = { "---", "Documentation:", "  CommentFormat: Doxygen" }
        if #lines > 0 then
          table.insert(header, "")
        end
        for _, line in ipairs(lines) do
          table.insert(header, line)
        end
        pcall(vim.fn.writefile, header, config_path)
      end
      ensure_clangd_doxygen_config()

      -- Configure clangd (C/C++) with argument placeholders and project-root include resolution
      vim.lsp.config("clangd", {
        cmd = {
          "clangd",
          "--log=error",
          "--background-index",
          "--clang-tidy",
          "--completion-style=detailed",
          "--function-arg-placeholders=1",
          "--enable-config",
        },
        root_dir = function(bufnr, on_dir)
          if not is_real_file_buf(bufnr) then return end
          local fname = vim.api.nvim_buf_get_name(bufnr)

          -- Find parent directory of any "src" folder in the file path
          local src_parent = nil
          for dir in vim.fs.parents(fname) do
            if vim.fs.basename(dir) == "src" then
              src_parent = vim.fs.dirname(dir)
              break
            end
          end

          local markers = {
            "compile_commands.json",
            "compile_flags.txt",
            ".clangd",
            ".clang-tidy",
            ".clang-format",
            "CMakeLists.txt",
            "Makefile",
            "meson.build",
            "configure.ac",
            ".git",
          }
          local root = vim.fs.root(fname, markers)
          if not root or root == vim.env.HOME then
            root = src_parent or vim.fn.getcwd()
          end

          on_dir(root)
        end,
        before_init = function(init_params, config)
          local include_dirs = {}
          local seen = {}
          local function add_dir(d)
            if d and d ~= "" and not seen[d] and vim.fn.isdirectory(d) == 1 then
              seen[d] = true
              table.insert(include_dirs, d)
            end
          end

          -- 1. Workspace root_dir
          add_dir(config.root_dir)

          -- 2. Add src/ and include/ directories under root_dir
          if config.root_dir then
            add_dir(vim.fs.joinpath(config.root_dir, "src"))
            add_dir(vim.fs.joinpath(config.root_dir, "kernel", "src"))
            add_dir(vim.fs.joinpath(config.root_dir, "include"))
            add_dir(vim.fs.joinpath(config.root_dir, "src", "drivers", "gfx"))
          end

          -- 3. Any ancestor directory that is named "src" or its parent
          local cur_buf = vim.api.nvim_get_current_buf()
          local fname = vim.api.nvim_buf_get_name(cur_buf)
          if fname ~= "" then
            for dir in vim.fs.parents(fname) do
              if vim.fs.basename(dir) == "src" then
                add_dir(dir)                    -- The src folder itself (e.g. repo/src)
                add_dir(vim.fs.dirname(dir))    -- The root parent (e.g. repo)
              end
            end
          end

          -- 4. Current working directory and its src/
          add_dir(vim.fn.getcwd())
          add_dir(vim.fs.joinpath(vim.fn.getcwd(), "src"))

          -- 5. Also add nested include directories if present
          local base_count = #include_dirs
          for i = 1, base_count do
            add_dir(vim.fs.joinpath(include_dirs[i], "include"))
          end

          -- 6. Cowabuga: Check if an active unity build include file is configured for this project
          local ok_cowabuga, cowabuga = pcall(require, "core.cowabuga")
          local unity_file = nil
          if ok_cowabuga then
            unity_file = cowabuga.get_unity_file(config.root_dir or cur_buf)
            if unity_file and vim.fn.filereadable(unity_file) == 1 then
              add_dir(vim.fs.dirname(unity_file))
            end
          end

          -- Pass -I<dir> and C standard flags via clangd initializationOptions.fallbackFlags
          init_params.initializationOptions = init_params.initializationOptions or {}
          local fallback_flags = init_params.initializationOptions.fallbackFlags or {}

          -- Only enable -ffreestanding if the project Makefile/build system explicitly requires freestanding/bare-metal.
          -- Never apply -ffreestanding globally, as it breaks hosted C++ standard headers (<iostream>, <vector>, etc.).
          local is_freestanding = false
          if config.root_dir then
            for _, mk_name in ipairs({ "GNUmakefile", "Makefile", "makefile" }) do
              local mk_path = vim.fs.joinpath(config.root_dir, mk_name)
              if vim.fn.filereadable(mk_path) == 1 then
                local lines = vim.fn.readfile(mk_path, "", 250)
                for _, line in ipairs(lines) do
                  if line:find("-ffreestanding") or line:find("-nostdinc") then
                    is_freestanding = true
                    break
                  end
                end
              end
              if is_freestanding then break end
            end
          end

          if is_freestanding then
            table.insert(fallback_flags, "-ffreestanding")
          end

          -- Enables standard 'restrict' keyword support in both C and C++ header contexts
          table.insert(fallback_flags, "-Drestrict=__restrict")

          -- Disable error limit to prevent compiler cutoff and "too many errors" diagnostic
          table.insert(fallback_flags, "-ferror-limit=0")

          -- If Cowabuga unity file is active, add -include <file> so all symbols/preamble are preloaded by LSP
          if unity_file and vim.fn.filereadable(unity_file) == 1 then
            table.insert(fallback_flags, "-include")
            table.insert(fallback_flags, unity_file)
          end

          for _, d in ipairs(include_dirs) do
            table.insert(fallback_flags, "-I" .. d)
          end
          init_params.initializationOptions.fallbackFlags = fallback_flags

          -- Also export CPATH so clangd resolves root-relative includes even with compile_commands.json
          if #include_dirs > 0 then
            config.cmd_env = config.cmd_env or {}
            local cpath = table.concat(include_dirs, ":")
            if vim.env.CPATH and vim.env.CPATH ~= "" then
              cpath = cpath .. ":" .. vim.env.CPATH
            end
            config.cmd_env.CPATH = cpath
          end
        end,
      })

      -- Configure pyright (Python)
      vim.lsp.config("pyright", {
        settings = {
          python = {
            analysis = {
              autoSearchPaths = true,
              useLibraryCodeForTypes = true,
              diagnosticMode = "workspace",
            }
          }
        }
      })

      -- Configure ts_ls (JavaScript/TypeScript)
      vim.lsp.config("ts_ls", {})

      -- Configure lua_ls (Lua)
      vim.lsp.config("lua_ls", {
        settings = {
          Lua = {
            runtime = {
              version = "LuaJIT",
            },
            diagnostics = {
              globals = { "vim" },
            },
            workspace = {
              library = vim.api.nvim_get_runtime_file("", true),
              checkThirdParty = false,
            },
            telemetry = {
              enable = false,
            },
          },
        },
      })

      -- Configure rust_analyzer (Rust)
      vim.lsp.config("rust_analyzer", {
        cmd = { "rust-analyzer" },
        root_dir = function(bufnr, on_dir)
          if not is_real_file_buf(bufnr) then return end
          local fname = vim.api.nvim_buf_get_name(bufnr)

          -- 1. Check for Cargo.toml
          local cargo_crate_dir = vim.fs.root(fname, { "Cargo.toml" })
          if cargo_crate_dir then
            local cmd = {
              "cargo",
              "metadata",
              "--no-deps",
              "--format-version",
              "1",
              "--manifest-path",
              vim.fs.joinpath(cargo_crate_dir, "Cargo.toml"),
            }
            local ok, proc = pcall(vim.system, cmd, { text = true })
            if ok and proc then
              local output = proc:wait()
              if output.code == 0 and output.stdout then
                local ok_json, result = pcall(vim.json.decode, output.stdout)
                if ok_json and result and result.workspace_root then
                  on_dir(vim.fs.normalize(result.workspace_root))
                  return
                end
              end
            end
            on_dir(cargo_crate_dir)
            return
          end

          -- 2. Check for rust-project.json
          local rust_proj = vim.fs.root(fname, { "rust-project.json" })
          if rust_proj then
            on_dir(rust_proj)
            return
          end

          -- 3. Standalone / non-Cargo Rust file:
          -- Avoid using .git root when no Cargo.toml or rust-project.json exists,
          -- as rust-analyzer fails to fetch a workspace and disables diagnostics.
          on_dir(fname)
        end,
        before_init = function(init_params, config)
          -- Automatically register standalone Rust files as linked projects
          local fname = vim.api.nvim_buf_get_name(0)
          local has_cargo = (fname ~= "") and vim.fs.root(fname, { "Cargo.toml", "rust-project.json" })
          if not has_cargo and fname ~= "" and fname:match("%.rs$") then
            config.settings = config.settings or {}
            config.settings["rust-analyzer"] = config.settings["rust-analyzer"] or {}
            local existing_linked = config.settings["rust-analyzer"].linkedProjects or {}
            local already_present = false
            for _, p in ipairs(existing_linked) do
              if p == fname then already_present = true break end
            end
            if not already_present then
              table.insert(existing_linked, fname)
            end
            config.settings["rust-analyzer"].linkedProjects = existing_linked
          end

          if config.settings and config.settings["rust-analyzer"] then
            init_params.initializationOptions = config.settings["rust-analyzer"]
          end
        end,
        settings = {
          ["rust-analyzer"] = {
            cargo = {
              allFeatures = true,
              loadOutDirsFromCheck = true,
              buildScripts = {
                enable = true,
              },
            },
            -- Check on save with Clippy
            check = {
              command = "clippy",
              enable = true,
            },
            procMacro = {
              enable = true,
            },
            diagnostics = {
              enable = true,
              experimental = {
                enable = true,
              },
            },
            inlayHints = {
              bindingModeHints = {
                enable = false,
              },
              chainingHints = {
                enable = true,
              },
              closingBraceHints = {
                enable = true,
                minLines = 25,
              },
              closureReturnTypeHints = {
                enable = "never",
              },
              lifetimeElisionHints = {
                enable = "never",
                useParameterNames = false,
              },
              parameterHints = {
                enable = true,
              },
              reborrowHints = {
                enable = "never",
              },
              typeHints = {
                enable = true,
                hideClosureInitialization = false,
                hideNamedConstructor = false,
              },
            },
          },
        },
      })

      -- Suppress spurious "Too many errors emitted, stopping now" diagnostic messages
      local orig_publish = vim.lsp.handlers["textDocument/publishDiagnostics"]
      vim.lsp.handlers["textDocument/publishDiagnostics"] = function(err, result, ctx, config)
        if result and result.diagnostics then
          local filtered = {}
          for _, diag in ipairs(result.diagnostics) do
            local msg = (diag.message or ""):lower()
            local code = tostring(diag.code or ""):lower()
            if not msg:find("too many errors") and not code:find("too_many_errors") then
              table.insert(filtered, diag)
            end
          end
          result.diagnostics = filtered
        end
        if orig_publish then
          orig_publish(err, result, ctx, config)
        else
          vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx, config)
        end
      end

      -- Enable servers
      vim.lsp.enable({ "clangd", "pyright", "ts_ls", "lua_ls", "rust_analyzer" })

      -- Configure diagnostic display behavior (preserving pure-ASCII glyphs/borders in TTY mode)
      local is_tty = vim.g.tty_mode == true
      vim.diagnostic.config({
        signs = {
          text = is_tty and {
            [vim.diagnostic.severity.ERROR] = "E",
            [vim.diagnostic.severity.WARN] = "W",
            [vim.diagnostic.severity.HINT] = "H",
            [vim.diagnostic.severity.INFO] = "I",
          } or {
            [vim.diagnostic.severity.ERROR] = "✘",
            [vim.diagnostic.severity.WARN] = "▲",
            [vim.diagnostic.severity.HINT] = "⚑",
            [vim.diagnostic.severity.INFO] = "»",
          },
        },
        virtual_text = {
          prefix = is_tty and "*" or "●",
        },
        update_in_insert = false,
        underline = true,
        severity_sort = true,
        float = {
          border = is_tty and { "+", "-", "+", "|", "+", "-", "+", "|" } or "rounded",
          source = "always",
        },
      })
    end
  },
}

-- ============================================================================
-- Optional Module: Markdown (lua/modules/markdown.lua)
-- ============================================================================
-- Self-contained module for Markdown rendering and distraction-free reader view.
-- Controlled via `markdown = true/false` in features.conf.
-- ============================================================================
local M = {}

M.name = "markdown"

M.plugins = {
    {
        "MeanderingProgrammer/render-markdown.nvim",
        dependencies = { "nvim-treesitter/nvim-treesitter", "nvim-tree/nvim-web-devicons" },
        ft = { "markdown" },
        opts = {
            heading = {
                enabled = true,
                sign = true,
                icons = { "󰲡 ", "󰲣 ", "󰲥 ", "󰲧 ", "󰲩 ", "󰲫 " },
            },
            code = {
                enabled = true,
                sign = false,
                style = "full",
                border = "thin",
            },
            bullet = {
                enabled = true,
                icons = { "●", "○", "◆", "◇" },
            },
            checkbox = {
                enabled = true,
            },
            anti_conceal = {
                enabled = false,
            },
            win_options = {
                conceallevel = {
                    default = 2,
                    rendered = 2,
                },
                concealcursor = {
                    default = "nc",
                    rendered = "nc",
                },
            },
            latex = {
                enabled = false,
            },
            pipe_table = {
                enabled = true,
                style = "full",
                border = {
                    "┌", "┬", "┐",
                    "├", "┼", "┤",
                    "└", "┴", "┘",
                    "│", "─",
                },
            },
            callout = {
                note = { raw = "[!NOTE]", rendered = "󰋽 Note", highlight = "RenderMarkdownInfo" },
                tip = { raw = "[!TIP]", rendered = "󰌶 Tip", highlight = "RenderMarkdownSuccess" },
                important = { raw = "[!IMPORTANT]", rendered = "󰅾 Important", highlight = "RenderMarkdownHint" },
                warning = { raw = "[!WARNING]", rendered = "󰀪 Warning", highlight = "RenderMarkdownWarn" },
                caution = { raw = "[!CAUTION]", rendered = "󰳦 Caution", highlight = "RenderMarkdownError" },
            },
        },
        config = function(_, opts)
            if vim.g.tty_mode then
                opts.heading = vim.tbl_deep_extend("force", opts.heading or {}, {
                    icons = { "# ", "## ", "### ", "#### ", "##### ", "###### " },
                })
                opts.bullet = vim.tbl_deep_extend("force", opts.bullet or {}, {
                    icons = { "*", "-", "+", "*" },
                })
                opts.pipe_table = vim.tbl_deep_extend("force", opts.pipe_table or {}, {
                    border = {
                        "+", "+", "+",
                        "+", "+", "+",
                        "+", "+", "+",
                        "|", "-",
                    },
                })
                opts.callout = {
                    note = { raw = "[!NOTE]", rendered = "[NOTE]", highlight = "RenderMarkdownInfo" },
                    tip = { raw = "[!TIP]", rendered = "[TIP]", highlight = "RenderMarkdownSuccess" },
                    important = { raw = "[!IMPORTANT]", rendered = "[IMPORTANT]", highlight = "RenderMarkdownHint" },
                    warning = { raw = "[!WARNING]", rendered = "[WARNING]", highlight = "RenderMarkdownWarn" },
                    caution = { raw = "[!CAUTION]", rendered = "[CAUTION]", highlight = "RenderMarkdownError" },
                }
            end

            require("render-markdown").setup(opts)
        end,
    },
    {
        "3rd/image.nvim",
        ft = { "markdown" },
        cond = function()
            return not vim.g.tty_mode and vim.g.mermaid_renderer == "image"
        end,
        opts = {
            backend = "kitty",
            processor = "magick_cli",
            integrations = {
                markdown = {
                    enabled = true,
                    clear_in_insert_mode = false,
                    download_remote_images = true,
                    only_render_image_at_cursor = false,
                    filetypes = { "markdown" },
                },
            },
            max_width_window_percentage = 80,
            max_height_window_percentage = 80,
            hijack_file_patterns = { "*.png", "*.jpg", "*.jpeg", "*.gif", "*.webp", "*.avif" },
        },
    },
    {
        "3rd/diagram.nvim",
        dependencies = { "3rd/image.nvim" },
        ft = { "markdown" },
        cond = function()
            return not vim.g.tty_mode and vim.g.mermaid_renderer == "image"
        end,
        opts = {
            renderer_options = {
                mermaid = {
                    background = "transparent",
                    theme = "dark",
                    scale = 3,
                },
            },
        },
    },
}

local mermaid_renderer_opts = {
    background = "transparent",
    theme = "dark",
    scale = 3,
}

local function open_diagram_at_cursor()
    local ok_integ, md_integ = pcall(require, "diagram/integrations/markdown")
    if not ok_integ then
        vim.notify("diagram.nvim não está carregado (verifique mermaid_renderer = image)", vim.log.levels.WARN)
        return
    end

    local bufnr = vim.api.nvim_get_current_buf()
    local diagrams = md_integ.query_buffer_diagrams(bufnr)
    if not diagrams or #diagrams == 0 then
        vim.notify("Nenhum diagrama encontrado neste buffer.", vim.log.levels.INFO)
        return
    end

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local row = vim.api.nvim_win_get_cursor(0)[1] - 1

    local target = nil
    for _, diagram in ipairs(diagrams) do
        local start_row = diagram.range.start_row
        local end_row = diagram.range.end_row
        for i = start_row, 0, -1 do
            if lines[i + 1] and lines[i + 1]:match("^%s*```") then
                start_row = i
                break
            end
        end
        for i = end_row, #lines - 1 do
            if lines[i + 1] and lines[i + 1]:match("^%s*```%s*$") then
                end_row = i
                break
            end
        end
        if row >= start_row and row <= end_row + 2 then
            target = diagram
            break
        end
    end

    if not target and #diagrams == 1 then
        target = diagrams[1]
    end

    if not target then
        vim.notify("Coloque o cursor em um bloco de diagrama (ex.: ```mermaid).", vim.log.levels.INFO)
        return
    end

    local renderer = nil
    for _, r in ipairs(md_integ.renderers) do
        if r.id == target.renderer_id then
            renderer = r
            break
        end
    end
    if not renderer then
        vim.notify("Renderer não encontrado: " .. tostring(target.renderer_id), vim.log.levels.ERROR)
        return
    end

    local opts = target.renderer_id == "mermaid" and mermaid_renderer_opts or {}
    local result = renderer.render(target.source, opts)
    if not result or not result.file_path then
        vim.notify("Falha ao renderizar o diagrama.", vim.log.levels.ERROR)
        return
    end

    local function open_file()
        if vim.fn.filereadable(result.file_path) == 0 then
            vim.notify("Imagem do diagrama não encontrada: " .. result.file_path, vim.log.levels.ERROR)
            return
        end
        vim.ui.open(result.file_path)
    end

    if result.job_id then
        vim.notify("Renderizando diagrama...", vim.log.levels.INFO)
        local timer = (vim.uv or vim.loop).new_timer()
        if not timer then return end
        timer:start(0, 100, vim.schedule_wrap(function()
            local status = vim.fn.jobwait({ result.job_id }, 0)
            if status[1] ~= -1 then
                if timer:is_active() then timer:stop() end
                if not timer:is_closing() then
                    timer:close()
                    open_file()
                end
            end
        end))
    else
        open_file()
    end
end

M.actions = {
    ["markdown:toggle_view"] = function()
        require("ui.markdown_view").toggle()
    end,
    ["markdown:toggle_render"] = function()
        local ok, rm = pcall(require, "render-markdown")
        if ok and rm.toggle then
            rm.toggle()
        else
            pcall(vim.cmd, "RenderMarkdown toggle")
        end
    end,
    ["markdown:open_diagram"] = open_diagram_at_cursor,
}

function M.setup()
    require("ui.markdown_view")
    if vim.g.mermaid_renderer ~= "image" then
        require("ui.mermaid_ascii").setup()
    end
    vim.api.nvim_create_user_command("ToggleMarkdownView", function()
        require("ui.markdown_view").toggle()
    end, { desc = "Toggle Markdown Reader Mode (Distraction-Free)" })
end

return M

local M = {}
local agy_buf = nil
local art_win = nil
local art_path = nil
local art_mtime = 0
local art_timer = nil

local function brain_root()
  return vim.fs.joinpath(vim.fn.expand("~"), ".gemini", "antigravity-cli", "brain")
end

local function list_recent_artifacts(limit)
  local uv = vim.uv or vim.loop
  local root = brain_root()
  local items = {}

  local root_fd = uv.fs_scandir(root)
  if not root_fd then
    return items
  end

  while true do
    local conv_name, conv_type = uv.fs_scandir_next(root_fd)
    if not conv_name then
      break
    end
    if conv_type == "directory" and not conv_name:match("^%.") then
      local conv_dir = vim.fs.joinpath(root, conv_name)
      local dir_fd = uv.fs_scandir(conv_dir)
      if dir_fd then
        while true do
          local fname, ftype = uv.fs_scandir_next(dir_fd)
          if not fname then
            break
          end
          if (ftype == "file" or ftype == nil)
            and fname:match("%.md$")
            and not fname:match("%.resolved")
          then
            local full = vim.fs.joinpath(conv_dir, fname)
            local st = uv.fs_stat(full)
            if st and st.mtime then
              local mt = (st.mtime.sec or 0) * 1000 + math.floor((st.mtime.nsec or 0) / 1e6)
              table.insert(items, {
                path = full,
                name = fname,
                conv = conv_name:sub(1, 8),
                mtime = mt,
              })
            end
          end
        end
      end
    end
  end

  table.sort(items, function(a, b)
    return a.mtime > b.mtime
  end)

  if limit and #items > limit then
    local out = {}
    for i = 1, limit do
      out[i] = items[i]
    end
    return out
  end
  return items
end

local function stop_artifact_watcher()
  if art_timer then
    pcall(function()
      art_timer:stop()
      art_timer:close()
    end)
    art_timer = nil
  end
end

local function open_artifact_in_pane(item, keep_focus_win)
  if not item or not item.path then
    return
  end

  local prev_win = keep_focus_win or vim.api.nvim_get_current_win()
  local reuse = art_win and vim.api.nvim_win_is_valid(art_win)

  if reuse then
    vim.api.nvim_set_current_win(art_win)
  else
    -- If cursor is inside the Antigravity terminal split, open to its left so chat stays visible.
    if agy_buf and vim.api.nvim_get_current_buf() == agy_buf then
      vim.cmd("aboveleft vsplit")
    else
      vim.cmd("topleft vsplit")
    end
    art_win = vim.api.nvim_get_current_win()
  end

  vim.cmd("silent keepalt view " .. vim.fn.fnameescape(item.path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].autoread = true
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.wo[art_win].wrap = true
  vim.wo[art_win].linebreak = true
  vim.wo[art_win].conceallevel = 2

  art_path = item.path
  art_mtime = item.mtime or 0

  if prev_win and vim.api.nvim_win_is_valid(prev_win) and prev_win ~= art_win then
    vim.api.nvim_set_current_win(prev_win)
  end
end

local function start_artifact_watcher()
  stop_artifact_watcher()
  local uv = vim.uv or vim.loop
  art_timer = uv.new_timer()
  art_timer:start(1500, 1500, vim.schedule_wrap(function()
    if not art_win or not vim.api.nvim_win_is_valid(art_win) then
      stop_artifact_watcher()
      art_win = nil
      return
    end
    local latest = list_recent_artifacts(1)[1]
    if not latest then
      return
    end
    if latest.path ~= art_path then
      open_artifact_in_pane(latest, vim.api.nvim_get_current_win())
    elseif latest.mtime > art_mtime then
      art_mtime = latest.mtime
      local buf = vim.api.nvim_win_get_buf(art_win)
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_call(buf, function()
          vim.cmd("silent! checktime")
        end)
      end
    end
  end))
end

function M.toggle_artifact()
  if art_win and vim.api.nvim_win_is_valid(art_win) then
    pcall(vim.api.nvim_win_close, art_win, true)
    art_win = nil
    stop_artifact_watcher()
    return
  end

  local latest = list_recent_artifacts(1)[1]
  if not latest then
    vim.notify("No Antigravity artifacts found in ~/.gemini/antigravity-cli/brain/", vim.log.levels.INFO)
    return
  end

  open_artifact_in_pane(latest, vim.api.nvim_get_current_win())
  start_artifact_watcher()
  vim.notify("Live artifact: " .. latest.name .. " (auto-reloads beside chat)", vim.log.levels.INFO)
end

function M.pick_artifact()
  local items = list_recent_artifacts(20)
  if #items == 0 then
    vim.notify("No Antigravity artifacts found.", vim.log.levels.INFO)
    return
  end

  vim.ui.select(items, {
    prompt = "Antigravity Artifacts:",
    format_item = function(item)
      local ts = os.date("%d/%m %H:%M", math.floor(item.mtime / 1000))
      return string.format("%s  [%s]  (%s)", item.name, item.conv, ts)
    end,
  }, function(choice)
    if not choice then
      return
    end
    open_artifact_in_pane(choice, vim.api.nvim_get_current_win())
    start_artifact_watcher()
  end)
end

function M.resize(target_percent)
  if vim.api.nvim_get_current_buf() ~= agy_buf then
    vim.notify("Cursor must be inside the Antigravity panel to resize!", vim.log.levels.WARN)
    return
  end
  local total_cols = vim.o.columns
  vim.cmd("vertical resize " .. math.floor(total_cols * target_percent))
end

function M.toggle_diffview()
  local ok, diffview_lib = pcall(require, "diffview.lib")
  if not ok then
    vim.cmd("DiffviewOpen")
    return
  end
  if next(diffview_lib.views) == nil then
    vim.cmd("DiffviewOpen")
  else
    vim.cmd("DiffviewClose")
  end
end

local function is_agy_running()
  if not agy_buf or not vim.api.nvim_buf_is_valid(agy_buf) then
    return false
  end
  local job_id = vim.b[agy_buf].terminal_job_id
  if not job_id then
    return false
  end
  return vim.fn.jobwait({ job_id }, 0)[1] == -1
end

function M.toggle(cmd_args)
  local slim_width = math.floor(vim.o.columns * 0.25)
  if is_agy_running() then
    local win = vim.fn.bufwinnr(agy_buf)
    if win ~= -1 then
      vim.cmd(win .. "wincmd w")
      vim.cmd("hide")
    else
      vim.cmd("belowright " .. slim_width .. "vsplit")
      vim.cmd("buffer " .. agy_buf)
      vim.opt_local.winfixwidth = true
      vim.cmd("startinsert")
    end
  else
    if agy_buf and vim.api.nvim_buf_is_valid(agy_buf) then
      pcall(vim.api.nvim_buf_delete, agy_buf, { force = true })
    end
    vim.cmd("belowright " .. slim_width .. "vsplit")
    local cmd = "terminal agy"
    if cmd_args and cmd_args ~= "" then
      cmd = cmd .. " " .. cmd_args
    end
    vim.cmd(cmd)
    agy_buf = vim.api.nvim_get_current_buf()
    vim.opt_local.winfixwidth = true
    if require("core.features").is_enabled("ai_diff") then
      local ai_diff = require("ai.ai_diff")
      ai_diff.start_watcher(is_agy_running)
      vim.api.nvim_create_autocmd("TermClose", {
        buffer = agy_buf,
        once = true,
        callback = function()
          ai_diff.stop_watcher()
          pcall(vim.cmd, "silent! checktime")
        end,
      })
    end
    vim.cmd("startinsert")
  end
end

function M.toggle_auto()
  M.toggle("--mode auto --dangerously-skip-permissions")
end

M.specs = {
  {
    "antigravity",
    virtual = true,
    config = function()
    end,
  },
}

return M

local M = {}

local vim = vim
local api = vim.api
local islist = vim.islist

--- Live configuration (merged defaults + user overrides).
---@type mason-scout.Config
local config = {
    ui = {
        border = "rounded",
        -- Width/height as screen percentage: 0 < n <= 1 (ratio) or 1 < n <= 100 (percent).
        width = 0.8,
        height = 0.75,
        title = "Mason",
        mappings = {
            move_up = "k",
            move_down = "j",
            toggle_select = "<Space>",
            install = "<CR>",
            uninstall = "X",
            ignore_category = "I",
            open_mason = "m",
            search = "/",
            next_match = "n",
            prev_match = "N",
            clear_search = "<Esc>",
            scroll_description_down = "<C-d>",
            scroll_description_up = "<C-u>",
            clear_selection = "R",
            toggle_help = "?",
            close = "q",
        },
    },
    excluded = {
        filetypes = {},
        buftypes = {},
    },
    detection = {
        LSP = true,
        Formatter = true,
        Linter = false,
        DAP = false,
    },
}

-- ============================================================================
-- Configuration merging
-- ============================================================================

--- Deep-merge `user` into `base`.
---
--- - If `base` is `nil`, `user` is used as-is.
--- - If types differ, `user` replaces `base`.
--- - If both are scalars, `user` replaces `base`.
--- - If both are arrays, `user` completely replaces `base`.
--- - If both are maps, they are merged recursively.
---
--- @param base any The base value.
--- @param user any The value to merge into `base`.
--- @return any merged
local function merge(base, user)
    if base == nil then return user end

    local base_type = type(base)
    if base_type ~= type(user) then
        return user
    elseif base_type ~= "table" then
        return user
    end

    --- @cast base table
    --- @cast user table

    -- Replace arrays entirely.
    if islist(base) and islist(user) then return user end

    -- Recursively merge maps.
    for k, v in pairs(user) do
        base[k] = merge(base[k], v)
    end

    return base
end

-- M.current is a read-only proxy over the live config table.
-- Direct writes are rejected; use config.override() instead.
M.current = setmetatable({}, {
    __index = config,
    __metatable = false,
    __newindex = function()
        error("Please use config.override() to update the config")
    end,
})

--- Deep-merge user options into the live config.
---@param override? mason-scout.Config User configuration to merge in.
---@return mason-scout.Config
function M.override(override)
	if override == nil then return M.current end

	for k, v in pairs(override) do
		config[k] = merge(config[k], v)
	end

	return M.current
end

--- Buffers/filetypes that are always ignored, regardless of user config.
--- These are special-purpose buffers where Mason Scout should never run.
local FORCED_EXCLUDED = {
    filetypes = {
        man = true,
        checkhealth = true,
        lspinfo = true,
        lazy = true,
        mason = true,
        oil = true,
        ["neo-tree"] = true,
        ["neo-tree-popup"] = true,
        trouble = true,
        NvimTree = true,
        alpha = true,
        dashboard = true,
        ministarter = true,
        snacks_dashboard = true,
        notify = true,
        snacks_notif = true,
        ["mason-scout"] = true,
        ["url-open"] = true,
    },
    buftypes = {
        help = true,
        nofile = true,
        nowrite = true,
        quickfix = true,
        terminal = true,
        prompt = true,
    },
}

--- Check if a buffer should be ignored based on excluded filetypes/buftypes.
---
-- Returns true for buffers with forced-excluded filetypes or buftypes
-- (e.g. terminal, quickfix, NvimTree), as well as any user-configured
-- exclusions.
---@param bufnr integer Buffer number to check.
---@return boolean
function M.should_ignore(bufnr)
	local excluded = config.excluded
	if not excluded then return false end

	local opts = { buf = bufnr }
	local buftype = api.nvim_get_option_value("buftype", opts)
	if FORCED_EXCLUDED.buftypes[buftype] then return true end

	local filetype = api.nvim_get_option_value("filetype", opts)
	if FORCED_EXCLUDED.filetypes[filetype] then return true end

	return vim.list_contains(excluded.filetypes or {}, filetype)
		or vim.list_contains(excluded.buftypes or {}, buftype)
end

return M

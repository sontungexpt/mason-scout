local M = {}

local vim = vim
local api = vim.api
local table_move = table.move

local Config = require("mason-scout.config")
local config = Config.current


--- @class (private) mason-scout.checker.LazyModule
--- @field Detector mason-scout.detector
--- @field Actions mason-scout.actions
--- @field Ignores mason-scout.ignores
--- @field Mason mason-scout.mason
local LazyModule = setmetatable({
    _path = {
        Detector = "mason-scout.detector",
        Actions = "mason-scout.actions",
        Ignores = "mason-scout.ignores",
        Mason = "mason-scout.mason",
	},
}, {
	__index = function(t, k)
		local name = t._path[k]
		if not name then return nil end
		local mod = require(name)
		rawset(t, k, mod)
		return mod
	end,
})

local DEBOUNCE_MS = 1500
local LSP_RETRY_MS = 60000

-- ============================================================================
-- State
-- ============================================================================

---@alias (private) mason-scout.checker.SeenCategories table<mason-scout.Category, boolean>
---@alias (private) mason-scout.checker.SeenByLang table<string, mason-scout.checker.SeenCategories>

--- Per-buffer scout state.
---@class (private) mason-scout.checker.BufState
---@field pending mason-scout.Category[]|nil Queued categories waiting for debounce.
---@field seen mason-scout.checker.SeenByLang|nil Seen categories by language (lang -> category -> true).
---@field debounce_timer uv.uv_timer_t|nil Pending debounce timer.
---@field lsp_retry_timer uv.uv_timer_t|nil Pending LSP retry timer.

---@type table<integer, mason-scout.checker.BufState>
local buffer_states = {}

--- Get or create per-buffer check state.
---@param bufnr integer Buffer handle.
---@return mason-scout.checker.BufState state Buffer state.
local function get_state(bufnr)
    local state = buffer_states[bufnr]
    if not state then
        state = {}
        buffer_states[bufnr] = state
    end
    return state
end

-- ============================================================================
-- Helpers
-- ============================================================================

--- Stops a timer if it is not nil or closing.
--- @param timer uv.uv_timer_t|nil
local function stop_timer(timer)
    if not timer or timer:is_closing() then return end
    timer:stop()
    timer:close()
end

--- Check whether a category was already handled for a buffer/language.
---@param bufnr integer
---@param lang string
---@param category mason-scout.Category
---@return boolean
local function is_seen(bufnr, lang, category)
    local state = buffer_states[bufnr]
    local by_lang = state and state.seen and state.seen[lang]
    return by_lang and by_lang[category] or false
end

--- Mark a category as handled for a buffer/language.
---@param bufnr integer
---@param lang string
---@param category mason-scout.Category
local function mark_seen(bufnr, lang, category)
    local state = get_state(bufnr)
    state.seen = state.seen or {}
    state.seen[lang] = state.seen[lang] or {}
    state.seen[lang][category] = true
    if category == "LSP" then
        stop_timer(state.lsp_retry_timer)
        state.lsp_retry_timer = nil
    end
end

--- Clear all cached state for a buffer.
---@param bufnr integer
local function clear_state(bufnr)
    local state = buffer_states[bufnr]
    if not state then return end
    stop_timer(state.debounce_timer)
    stop_timer(state.lsp_retry_timer)
    buffer_states[bufnr] = nil
end

api.nvim_create_autocmd("BufDelete", {
    group = api.nvim_create_augroup("mason-scout-cleanup", { clear = true }),
    callback = function(args)
        clear_state(args.buf)
    end,
})



-- ============================================================================
-- Scheduling
-- ============================================================================

local retry_lsp_check -- forward declaration (mutual reference with check)


--- Detect whether a category is missing for a buffer.
---@param category mason-scout.Category
---@param bufnr integer
---@param ft string
---@return boolean missing
---@return boolean pending
local function check_category(category, bufnr, ft)
    if category == "LSP" then return LazyModule.Detector.missing_lsp(bufnr) end
    if category == "Formatter" then return LazyModule.Detector.missing_formatter(bufnr), false end
    if category == "Linter" then return LazyModule.Detector.missing_linter(ft), false end
    if category == "DAP" then return LazyModule.Detector.missing_dap(bufnr), false end
    return false, false
end

--- Queue a debounced missing-tool check for a buffer.
---@param bufnr integer Buffer handle.
---@param categories mason-scout.Category[] Categories to check.
local function check(bufnr, categories)
    if Config.should_ignore(bufnr) then return end

    local state = get_state(bufnr)
    local pending = state.pending or {}
    state.pending = pending
    if table_move then
        table_move(categories, 1, #categories, #pending + 1, pending)
    else
        local n = #pending
        for i = 1, #categories do
            pending[n + i] = categories[i]
        end
    end

    stop_timer(state.debounce_timer)
    local timer
    timer = vim.defer_fn(function()
        local current = buffer_states[bufnr]
        if not current or current.debounce_timer ~= timer then return end
        current.debounce_timer = nil

        local pending = current.pending
        current.pending = nil
        if not (pending and pending[1]) or not api.nvim_buf_is_loaded(bufnr) then return end

        local lang = LazyModule.Actions.resolve_lang(bufnr)
        if not lang then return end

        local ft = vim.bo[bufnr].filetype or ""

        local seen = {}
        local pending_categories = {}
        for i = 1, #pending do
            local category = pending[i]
            if not seen[category] then
                seen[category] = true
                pending_categories[#pending_categories + 1] = category
            end
        end

        local items_by_category, category_order, first_missing

        for i = 1, #pending_categories do
            local category = pending_categories[i]
            if config.detection and not config.detection[category] then goto continue end
            if is_seen(bufnr, lang, category) then goto continue end
			if LazyModule.Ignores.is_ignored(category, lang) then goto continue end

            local missing, pending_init = check_category(category, bufnr, ft)
            if pending_init then
                retry_lsp_check(bufnr)
                goto continue
            end
            if not missing then goto continue end

            if not items_by_category then
                local pkgs, total = LazyModule.Mason.find_pkgs(lang)
                if total == 0 then return end
                items_by_category, category_order = LazyModule.Actions.build_items_by_category(pkgs, lang, total)
            end

            if items_by_category[category] then
                mark_seen(bufnr, lang, category)
                first_missing = first_missing or category
            end

            ::continue::
        end

        if first_missing then
            LazyModule.Actions.show(lang, items_by_category, category_order, first_missing)
        end
    end, DEBOUNCE_MS)
    state.debounce_timer = timer
end

--- Retry LSP detection later for a buffer with an initializing client.
---@param bufnr integer Buffer handle.
retry_lsp_check = function(bufnr)
    local state = get_state(bufnr)
    local existing = state.lsp_retry_timer
    if existing and not existing:is_closing() then return end

    local timer
    timer = vim.defer_fn(function()
        local current = buffer_states[bufnr]
        if not current or current.lsp_retry_timer ~= timer then return end
        current.lsp_retry_timer = nil
        if not api.nvim_buf_is_loaded(bufnr) then return end
        check(bufnr, { "LSP" })
    end, LSP_RETRY_MS)
    state.lsp_retry_timer = timer
end

M.check = check

return M

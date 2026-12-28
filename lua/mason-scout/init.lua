local M = {}

local api = vim.api

local DEBOUNCE_MS = 1500
local LSP_RETRY_MS = 60000

-- ============================================================================
-- State
-- ============================================================================

---@alias ScoutSeenCategories table<MasonCategory, boolean>
---@alias ScoutSeenByLang table<string, ScoutSeenCategories>

--- Per-buffer scout state.
---@class ScoutBufState
---@field pending string[]|nil Queued autocmd event names waiting for debounce.
---@field seen ScoutSeenByLang|nil Seen categories by language (lang -> category -> true).
---@field debounce_timer uv.uv_timer_t|nil Pending debounce timer.
---@field lsp_retry_timer uv.uv_timer_t|nil Pending LSP retry timer.

---@type table<integer, ScoutBufState>
local buffers = setmetatable({}, {
	__index = function(t, bufnr)
		local st = {}
		rawset(t, bufnr, st)
		return st
	end,
})

-- ============================================================================
-- Helpers
-- ============================================================================

local function stop_timer(timer)
	if not timer or timer:is_closing() then return end
	timer:stop()
	timer:close()
end

--- Get buffer language (filetype or filename match), lowercased.
---@param bufnr integer
---@return string|nil
local function get_buf_lang(bufnr)
	local lang = vim.bo[bufnr].filetype
	if not lang or lang == "" then
		lang = vim.filetype.match({ filename = api.nvim_buf_get_name(bufnr) })
	end
	if not lang or lang == "" then return nil end
	return lang:lower()
end

--- UI callbacks (lang captured for per-language suppression).
---@param lang string
---@return Handlers
local function build_ui_handlers(lang)
	local mason = require("mason-scout.mason")
	local suppression = require("mason-scout.suppression")
	return {
		on_suppress = function(category) suppression.suppress(category, lang) end,
		on_install = function(pkgs, on_done) mason.install(pkgs, on_done) end,
		on_uninstall = function(pkgs, on_done) mason.uninstall(pkgs, on_done) end,
	}
end

--- Group packages into tab items keyed by category (a package can appear in multiple).
---@param pkgs MasonPkg[]
---@param lang string
---@return table<string, TabItem[]>
---@return string[]
local function group_into_tabs(pkgs, lang)
	local tabs, order = {}, {}
	if #pkgs == 0 then return tabs, order end

	local is_recommended = require("mason-scout.recommendations").is_recommended
	for i = 1, #pkgs do
		local pkg = pkgs[i]
		local spec = pkg and pkg.spec
		local categories = spec and spec.categories
		if categories then
			for j = 1, #categories do
				local category = categories[j]
				local items = tabs[category]
				if not items then
					items = {}
					tabs[category] = items
					order[#order + 1] = category
				end
				items[#items + 1] = {
					name = spec.name,
					description = spec.description or spec.name,
					installed = pkg.installed or false,
					selected = false,
					recommended = is_recommended(lang, spec.name, category),
				}
			end
		end
	end

	table.sort(order)
	return tabs, order
end

--- Check whether a category was already handled for a buffer/language.
---@param bufnr integer
---@param lang string
---@param category MasonCategory
---@return boolean
local function has_seen(bufnr, lang, category)
	local st = rawget(buffers, bufnr)
	local by_lang = st and st.seen and st.seen[lang]
	return by_lang and by_lang[category] or false
end

--- Mark a category as handled for a buffer/language.
---@param bufnr integer
---@param lang string
---@param category MasonCategory
local function mark_seen(bufnr, lang, category)
	local st = buffers[bufnr]
	st.seen = st.seen or {}
	st.seen[lang] = st.seen[lang] or {}
	st.seen[lang][category] = true
	if category == "LSP" then
		stop_timer(st.lsp_retry_timer)
		st.lsp_retry_timer = nil
	end
end

--- Clear all cached state for a buffer.
---@param bufnr integer
local function clear_state(bufnr)
	local st = rawget(buffers, bufnr)
	if not st then return end
	stop_timer(st.debounce_timer)
	stop_timer(st.lsp_retry_timer)
	buffers[bufnr] = nil
end

-- ============================================================================
-- Scheduling
-- ============================================================================

local schedule_lsp_retry -- forward declaration (mutual reference with schedule_check)

--- Map an autocmd event to detection categories.
---@param event string
---@param ft string
---@return MasonCategory[]?
local function resolve_categories(event, ft)
	if event == "BufWritePost" then
		return { "DAP", "Formatter", "Linter" }
	end
	if event == "FileType" or event == "BufReadPost" or event == "BufNewFile" then
		return { "LSP" }
	end
end

--- Detect whether a category is missing for a buffer.
---@param category MasonCategory
---@param bufnr integer
---@param ft string
---@return boolean missing
---@return boolean pending
local function detect_missing(category, bufnr, ft)
	local detector = require("mason-scout.detector")
	if category == "LSP" then return detector.missing_lsp(bufnr) end
	if category == "Formatter" then return detector.missing_formatter(bufnr), false end
	if category == "Linter" then return detector.missing_linter(ft), false end
	if category == "DAP" then return detector.missing_dap(bufnr), false end
	return false, false
end

--- Schedule a debounced detection pass for a buffer.
---@param bufnr integer
---@param event string
local function schedule_check(bufnr, event)
	local config = require("mason-scout.config")
	if config.should_ignore(bufnr) then return end

	local st = buffers[bufnr]
	st.pending = st.pending or {}
	st.pending[#st.pending + 1] = event

	stop_timer(st.debounce_timer)
	local timer
	timer = vim.defer_fn(function()
		local cur = rawget(buffers, bufnr)
		if not cur or cur.debounce_timer ~= timer then return end
		cur.debounce_timer = nil

		local events = cur.pending
		cur.pending = nil
		if not events or #events == 0 or not api.nvim_buf_is_loaded(bufnr) then return end

		local lang = get_buf_lang(bufnr)
		if not lang then return end

		local ft = vim.bo[bufnr].filetype or ""
		local checked = {}
		local tab_pkgs
		local tab_order
		local detection = config.current.detection

		local categories = {}
		local n = 0
		for i = 1, #events do
			local ev_categories = resolve_categories(events[i], ft)
			if ev_categories then
				for c = 1, #ev_categories do
					n = n + 1
					categories[n] = ev_categories[c]
				end
			end
		end

		local missing_categories = {}
		local missing_n = 0

		for i = 1, n do
			local category = categories[i]
			if not checked[category] then
				checked[category] = true
				if (not detection or detection[category]) and not has_seen(bufnr, lang, category) then
					if not require("mason-scout.suppression").is_suppressed(category, lang) then
						local missing, pending_init = detect_missing(category, bufnr, ft)
						if pending_init then
							schedule_lsp_retry(bufnr)
						elseif missing then
							if not tab_pkgs then
								local pkgs = require("mason-scout.mason").find_pkgs(lang)
								if #pkgs == 0 then return end
								tab_pkgs, tab_order = group_into_tabs(pkgs, lang)
							end

							if tab_pkgs[category] then
								mark_seen(bufnr, lang, category)
								missing_n = missing_n + 1
								missing_categories[missing_n] = category
							end
						end
					end
				end
			end
		end

		if missing_n > 0 then
			require("mason-scout.ui").open_tabs(
				("mason-scout: %s"):format(lang),
				tab_pkgs,
				tab_order,
				missing_categories[1],
				build_ui_handlers(lang)
			)
		end
	end, DEBOUNCE_MS)
	st.debounce_timer = timer
end

--- Schedule a delayed LSP recheck for a buffer with an initializing client.
---@param bufnr integer
schedule_lsp_retry = function(bufnr)
	local st = buffers[bufnr]
	local existing = st.lsp_retry_timer
	if existing and not existing:is_closing() then return end

	local timer
	timer = vim.defer_fn(function()
		local cur = rawget(buffers, bufnr)
		if not cur or cur.lsp_retry_timer ~= timer then return end
		cur.lsp_retry_timer = nil
		if not api.nvim_buf_is_loaded(bufnr) then return end
		schedule_check(bufnr, "FileType")
	end, LSP_RETRY_MS)
	st.lsp_retry_timer = timer
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Open the UI for the current buffer.
function M.open()
	local bufnr = api.nvim_get_current_buf()
	local config = require("mason-scout.config")
	if config.should_ignore(bufnr) then return end

	local lang = get_buf_lang(bufnr)
	if not lang then return end

	local pkgs = require("mason-scout.mason").find_pkgs(lang)
	local tab_pkgs, tab_order = group_into_tabs(pkgs, lang)
	require("mason-scout.ui").open_tabs("mason-scout: " .. lang, tab_pkgs, tab_order, nil, build_ui_handlers(lang))
end

--- Register the `:MasonScout` user command and its subcommands.
local function setup_command()
	---@type { name: string, desc: string, run: fun() }[]
	local subcommands = {
		{ name = "ui", desc = "open the UI for the current buffer", run = M.open },
		{
			name = "unsuppress-all",
			desc = "show every suppressed suggestion again",
			run = function() require("mason-scout.suppression").reset() end,
		},
	}

	vim.api.nvim_create_user_command("MasonScout", function(cmd)
		local name = cmd.args == "" and "ui" or cmd.args
		for _, sc in ipairs(subcommands) do
			if sc.name == name then
				sc.run()
				return
			end
		end

		local lines = { ("Unknown subcommand '%s'. Available:"):format(name) }
		for _, sc in ipairs(subcommands) do
			lines[#lines + 1] = ("  %s  %s"):format(sc.name, sc.desc)
		end
		require("mason-scout.logger").warn(table.concat(lines, "\n"))
	end, {
		nargs = "?",
		desc = "Mason Scout: open UI for current buffer",
		force = true,
		complete = function(arg_lead, cmdline)
			if cmdline:find("^%s*%S+%s+%S+%s") then return {} end
			local results = {}
			for _, sc in ipairs(subcommands) do
				if vim.startswith(sc.name, arg_lead) then results[#results + 1] = sc.name end
			end
			return results
		end,
	})
end

--- Initialise the plugin.
---@param opts? table
function M.setup(opts)
	if opts then require("mason-scout.config").merge(opts) end

	api.nvim_create_autocmd({
		"BufDelete",
		"BufReadPost",
		"BufNewFile",
		"FileType",
		"BufWritePost",
	}, {
		group = api.nvim_create_augroup("mason-scout", { clear = true }),
		callback = function(args)
			if args.event == "BufDelete" then
				clear_state(args.buf)
				return
			end

			schedule_check(args.buf, args.event)
		end,
	})

	setup_command()
end

return M

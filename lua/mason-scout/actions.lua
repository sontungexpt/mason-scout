---@class mason-scout.actions
local M = {}

local api = vim.api

--- Resolve the effective language for a buffer.
--- Uses the buffer filetype first, then falls back to `vim.filetype.match()`.
---@param bufnr integer Buffer handle.
---@return string|nil lang Lowercased language name, or `nil` when unavailable.
function M.resolve_lang(bufnr)
	local lang = api.nvim_get_option_value("filetype", { buf = bufnr })
	if lang == "" then
		lang = vim.filetype.match({ filename = api.nvim_buf_get_name(bufnr) }) or ""
	end
	if lang == "" then return nil end
	return lang:lower()
end

--- Build UI action callbacks for a language.
---@param lang string Buffer language used for suppression keys.
---@return mason-scout.ui.Handlers handlers Callback table consumed by the UI.
function M.build_handlers(lang)
	return {
        on_ignore_category = function(category)
            require("mason-scout.ignores").add(category, lang)
        end,
        on_install = function(pkgs, on_done)
            require("mason-scout.mason").install(pkgs, on_done)
        end,
        on_uninstall = function(pkgs, on_done)
            require("mason-scout.mason").uninstall(pkgs, on_done)
        end,
	}
end

--- Group matching Mason packages into UI items by category.
--- A package may appear in multiple categories.
---@param pkgs mason-scout.mason.Package[] Matching Mason packages.
---@param lang string Buffer language used for recommendation lookup.
---@param total? integer Number of packages in `pkgs` (defaults to `#pkgs`).
---@return table<string, mason-scout.ui.Item[]> items_by_category Items keyed by category.
---@return string[] category_order Sorted category display order.
function M.build_items_by_category(pkgs, lang, total)
	local items_by_category, category_order = {}, {}
	local n = total or #pkgs
	if n == 0 then return items_by_category, category_order end

	local catalog = require("mason-scout.catalog")
	for i = 1, n do
		local pkg = pkgs[i]
		local spec = pkg.spec
		local categories = spec.categories
		if categories then
			for j = 1, #categories do
				local category = categories[j]
				local items = items_by_category[category]
				if not items then
					items = {}
					items_by_category[category] = items
					category_order[#category_order + 1] = category
				end
				items[#items + 1] = {
					name = spec.name,
					description = spec.description or spec.name,
					installed = pkg.installed or false,
					selected = false,
					recommended = catalog.has(lang, spec.name, category),
				}
			end
		end
	end

	table.sort(category_order)
	return items_by_category, category_order
end

---Open the Mason Scout UI for prepared category data.
---@param lang string Buffer language shown in the UI context.
---@param items_by_category table<string, mason-scout.ui.Item[]> Items keyed by category.
---@param category_order string[] Category display order.
---@param initial_category? string Category to focus initially.
---@return nil # Opens the UI window.
function M.show(lang, items_by_category, category_order, initial_category)
	require("mason-scout.ui").open(items_by_category, category_order, {
		title = "mason-scout",
		subtitle = initial_category
			and ("Missing " .. initial_category .. " packages for " .. lang)
			or ("Packages for " .. lang),
		initial_category = initial_category,
		handlers = M.build_handlers(lang),
	})
end

---Resolve the current buffer and open the Mason Scout UI for it.
---Does nothing for ignored buffers, unresolved languages, or when no packages match.
---@return nil # No-op when buffer/lang/packages are not applicable.
function M.open()
	local bufnr = api.nvim_get_current_buf()
	if require("mason-scout.config").should_ignore(bufnr) then
		return
	end

	local lang = M.resolve_lang(bufnr)
	if not lang then return end

	local pkgs, total = require("mason-scout.mason").find_pkgs(lang)
	if total == 0 then return end

	local items_by_category, category_order = M.build_items_by_category(pkgs, lang, total)
	M.show(lang, items_by_category, category_order)
end

return M

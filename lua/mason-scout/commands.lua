local actions = require("mason-scout.actions")
local ignores = require("mason-scout.ignores")

--- Show ignored category/language pairs.
---@return nil
local function show_ignored()
	vim.api.nvim_echo({ { ignores.inspect(), "Normal" } }, true, {})
end

return {
	run = actions.open,
	open = {
		desc = "Open suggestions for the current buffer",
		run = actions.open,
	},
	ignore = {
		desc = "Manage ignored suggestions",
		run = show_ignored,
		reset = {
			desc = "Clear ignored suggestions",
			run = ignores.clear,
		},
		state = {
			desc = "Show ignored suggestions",
			run = show_ignored,
		},
	},
}

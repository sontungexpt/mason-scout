local actions = require("mason-scout.actions")
local ignores = require("mason-scout.ignores")

local NOTIFY_OPTS = { title = "mason-scout" }

local function show_ignored()
	vim.notify(ignores.inspect(), vim.log.levels.INFO, NOTIFY_OPTS)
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

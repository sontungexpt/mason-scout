local actions = require("mason-scout.actions")
local ignores = require("mason-scout.ignores")

local function show_ignored()
	vim.notify(ignores.inspect(), vim.log.levels.INFO, { title = "mason-scout" })
end

local commands = {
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

return commands

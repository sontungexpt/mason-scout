local M = {}

local api = vim.api

--- Initialise the plugin.
---@param opts? mason-scout.Config
function M.setup(opts)
	if opts and next(opts) then
		require("mason-scout.config").override(opts)
	end

	api.nvim_create_user_command("MasonScout", function(cmd)
		local commands = require("mason-scout.commands")
		local args = vim.split(cmd.args, "%s+", { trimempty = true })

		local node = commands --[[@as table<string, any>]]
		for i = 1, #args do
			node = node[args[i]]
			if type(node) ~= "table" then break end
		end

		if type(node) == "table" and type(node.run) == "function" then
			node.run()
		else
			error(("Unknown command: :MasonScout %s"):format(table.concat(args, " ")))
		end
	end, {
		nargs = "*",
		desc = "Mason Scout",
		force = true,
		complete = function(arg_lead, cmdline)
			local commands = require("mason-scout.commands")
			local parts = vim.split(cmdline, "%s+", { trimempty = true })
			local trailing_space = cmdline:match("%s$") ~= nil

			local node = commands --[[@as table<string, any>]]
			local limit = (trailing_space and #parts) or (#parts - 1)
			for i = 2, limit do
				local next_node = node[parts[i]]
				if type(next_node) ~= "table" then return {} end
				node = next_node --[[@as table<string, any>]]
			end

			local candidates = {}
			for name, child in pairs(node) do
				if type(child) == "table" and name ~= "desc" and name ~= "run" then
					candidates[#candidates + 1] = name
				end
			end
			if arg_lead == "" then return candidates end
			return vim.fn.matchfuzzy(candidates, arg_lead)
		end,
	})

	api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePost" }, {
		group = api.nvim_create_augroup("mason-scout", { clear = true }),
		callback = function(args)
			local categories = args.event == "BufWritePost"
				and { "Formatter", "Linter" }
				or { "LSP", "DAP" }
			require("mason-scout.checker").check(args.buf, categories)
		end,
	})
end

--- @see mason-scout.actions.open
function M.open()
	return require("mason-scout.actions").open()
end

return M

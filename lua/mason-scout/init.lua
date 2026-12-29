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

		local node = commands
		for i = 1, #args do
			local next_node = node[args[i]]
			if type(next_node) ~= "table" then
				local lines = { ("Unknown subcommand '%s'. Available:"):format(table.concat(args, " ", 1, i)) }
				for name, child in pairs(node) do
					if type(child) == "table" and name ~= "desc" and name ~= "run" then
						lines[#lines + 1] = ("  %s  %s"):format(name, child.desc or "")
					end
				end
				require("mason-scout.logger").warn(table.concat(lines, "\n"))
				return
			end
			node = next_node
		end

		if type(node.run) == "function" then
			node.run()
			return
		end

		local lines = { ("Usage: :MasonScout %s <%s>"):format(table.concat(args, " "), "subcommand") }
		for name, child in pairs(node) do
			if type(child) == "table" and name ~= "desc" and name ~= "run" then
				lines[#lines + 1] = ("  %s  %s"):format(name, child.desc or "")
			end
		end
		require("mason-scout.logger").warn(table.concat(lines, "\n"))
	end, {
		nargs = "*",
		desc = "Mason Scout",
		force = true,
		complete = function(arg_lead, cmdline)
			local commands = require("mason-scout.commands")
			local parts = vim.split(cmdline, "%s+", { trimempty = true })
			local trailing_space = cmdline:match("%s$") ~= nil

			local node = commands
			local depth = #parts
			if depth ~= 0 then
				local limit = (trailing_space and depth) or (depth - 1)
				for i = 2, limit do
					local next_node = node[parts[i]]
					if type(next_node) ~= "table" then
						return {}
					end
					node = next_node
				end
			end

			local results = {}
			for name, child in pairs(node) do
				if type(child) == "table" and name ~= "desc" and name ~= "run" and vim.startswith(name, arg_lead) then
					results[#results + 1] = name
				end
			end
			table.sort(results)
			return results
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

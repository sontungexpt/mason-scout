local M = {}

local NOTIFY_OPTS = { title = "mason-scout" }

---@param msg string Message to show.
---@return nil # Schedules notification.
function M.info(msg)
	vim.schedule(function()
		vim.notify(msg, vim.log.levels.INFO, NOTIFY_OPTS)
	end)
end

---@param msg string Message to show.
---@return nil # Schedules notification.
function M.warn(msg)
	vim.schedule(function()
		vim.notify(msg, vim.log.levels.WARN, NOTIFY_OPTS)
	end)
end

---@param msg string Message to show.
---@return nil # Schedules notification.
function M.error(msg)
	vim.schedule(function()
		vim.notify(msg, vim.log.levels.ERROR, NOTIFY_OPTS)
	end)
end

---@param msg string Message to show.
---@return nil # Schedules notification.
function M.debug(msg)
	vim.schedule(function()
		vim.notify(msg, vim.log.levels.DEBUG, NOTIFY_OPTS)
	end)
end

return M

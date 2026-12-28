local M = {}

local TITLE_OPTS = { title = "mason-scout" }


M.info = function(msg)
  vim.schedule(function()
    vim.notify(msg, vim.log.levels.INFO, TITLE_OPTS)
  end)
end

M.warn = function(msg)
  vim.schedule(function()
    vim.notify(msg, vim.log.levels.WARN, TITLE_OPTS)
  end)
end

M.error = function(msg)
  vim.schedule(function()
    vim.notify(msg, vim.log.levels.ERROR, TITLE_OPTS)
  end)
end

M.debug = function(msg)
  vim.schedule(function()
    vim.notify(msg, vim.log.levels.DEBUG, { title = "MasonScout" })
  end)
end

return M

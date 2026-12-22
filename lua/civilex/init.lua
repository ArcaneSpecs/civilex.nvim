local M = {}

local config = require("civilex.config")
local cache = require("civilex.cache")
local ui = require("civilex.ui")

M.config = config.defaults

function M.setup(opts)
	M.config = config.get(opts)
	cache.setup(M.config)

	vim.filetype.add({ extension = { prompt = "prompt" } })

	local k = M.config.keys
	vim.keymap.set("n", k.browse, function()
		ui.open(M.config)
	end, { desc = "Civilex: Browse civitai prompts" })
	vim.keymap.set("n", k.models, function()
		ui.open(M.config, "models")
	end, { desc = "Civilex: Browse prompts by model" })
	vim.keymap.set("n", k.tags, function()
		ui.open(M.config, "tags")
	end, { desc = "Civilex: Browse prompts by tag" })
	vim.keymap.set("n", k.search, function()
		ui.open(M.config, "search")
	end, { desc = "Civilex: Search civitai prompts" })
	vim.keymap.set("n", k.refresh, function()
		if ui.state.active then
			ui.actions.refresh()
		else
			ui.open(M.config)
			ui.actions.refresh()
		end
	end, { desc = "Civilex: Refresh civitai prompts" })
	vim.keymap.set("n", "<leader>pp", function()
		ui.open(M.config, "gallery")
	end, { desc = "Civilex: Open civilex UI in gallery mode" })
	vim.keymap.set("i", k.insert_mode, function()
		ui.open(M.config)
	end, { desc = "Civilex: Browse civitai prompts" })

	vim.api.nvim_create_user_command("Civilex", function()
		ui.open(M.config)
	end, { desc = "Open the civilex browser" })

	vim.api.nvim_create_user_command("CivilexModels", function()
		ui.open(M.config, "models")
	end, { desc = "Open civilex in model browser mode" })

	vim.api.nvim_create_user_command("CivilexTags", function()
		ui.open(M.config, "tags")
	end, { desc = "Open civilex in tag browser mode" })

	vim.api.nvim_create_user_command("CivilexSearch", function()
		ui.open(M.config, "search")
	end, { desc = "Open civilex with the search bar focused" })

	vim.api.nvim_create_user_command("CivilexSite", function(opts)
		local site = vim.trim(opts.args)
		if site == "" then
			site = config.next_site(M.config)
		end
		if not config.sites[site] then
			vim.notify("civilex: site must be red or com", vim.log.levels.WARN)
			return
		end
		config.set_site(M.config, site)
		vim.notify("civilex: active site is now " .. M.config.api_base, vim.log.levels.INFO)
	end, { nargs = "?", desc = "Switch between civitai.red and civitai.com" })

	vim.api.nvim_create_user_command("CivilexApiKey", function(opts)
		local key = vim.trim(opts.args)
		M.config.api_key = key
		if ui.state.active then
			ui.state.cfg.api_key = key
			ui.actions.refresh()
		end
		vim.notify(
			key == "" and "civilex: API key cleared (anonymous)" or "civilex: API key enabled",
			vim.log.levels.INFO
		)
	end, { nargs = "?", desc = "Set the Civitai API key for this session" })

	vim.api.nvim_create_user_command("CivilexClearCache", function()
		cache.clear()
		ui.actions.reset_session()
		vim.notify("civilex: cache cleared", vim.log.levels.INFO)
	end, { desc = "Clear civilex cache" })
end

return M

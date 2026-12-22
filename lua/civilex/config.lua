local M = {}

local function env_key()
	if vim.env.CIVITAI_API_KEY and vim.env.CIVITAI_API_KEY ~= "" then
		return vim.env.CIVITAI_API_KEY
	end
	if vim.env.CIVITAI_TOKEN and vim.env.CIVITAI_TOKEN ~= "" then
		return vim.env.CIVITAI_TOKEN
	end
	local source = debug.getinfo(1, "S").source
	if source:sub(1, 1) ~= "@" then
		return ""
	end
	local root = vim.fn.fnamemodify(source:sub(2), ":h:h:h")
	local f = io.open(root .. "/.env", "r")
	if not f then
		return ""
	end
	local key = ""
	for line in f:lines() do
		line = vim.trim(line)
		if line ~= "" and not line:match("^#") then
			local name, value = line:match("^([%w_]+)%s*=%s*(.+)$")
			if name == "CIVITAI_API_KEY" or name == "CIVITAI_TOKEN" then
				key = vim.trim(value)
				break
			elseif not name and line:match("^[%w]+$") then
				key = line
				break
			end
		end
	end
	f:close()
	return key
end

M.sites = {
	red = "https://civitai.red",
	com = "https://civitai.com",
}

M.defaults = {
	site = "red",
	browsing_level = 31,
	api_key = env_key(),
	cache_dir = vim.fn.stdpath("cache") .. "/civilex",
	fetch = {
		limit = 100,
		pages = 4,
		search_limit = 100,
		search_pages = 25,
		search_target = 200,
		sort = "Most Reactions",
		period = "Month",
		min_likes = 0,
		sorts = { "Most Reactions", "Most Comments", "Most Collected", "Newest", "Oldest" },
	},
	models = {
		limit = 50,
		sort = "Most Images",
		period = "AllTime",
		sorts = { "Most Images", "Most Downloaded", "Most Liked", "Newest" },
	},
	base_models = {
		"Krea 2",
		"SDXL 1.0",
		"SDXL Lightning",
		"SD 1.5",
		"Pony",
		"Flux.1 D",
		"Flux.1 S",
		"Illustrious",
		"Qwen",
		"ZImageTurbo",
		"ZImageBase",
		"Wan Video 14B t2v",
		"Hunyuan Video",
		"LTXV",
		"CogVideoX",
		"NoobAI",
		"SD 3",
		"SD 3.5",
		"PixArt a",
		"Other",
	},
	ui = {
		width = 0.96,
		height = 0.86,
		details_width = 44,
		thumb_width = 24,
		thumb_height = 12,
		cell_gap = 2,
	},
	keys = {
		browse = "<leader>pc",
		models = "<leader>pm",
		tags = "<leader>pt",
		search = "<leader>ps",
		refresh = "<leader>pr",
		insert_mode = "<A-p>",
	},
}

function M.get(opts)
	local cfg = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
	cfg.api_base = M.sites[cfg.site] or M.sites.red
	if opts == nil or opts.browsing_level == nil then
		cfg.browsing_level = cfg.site == "com" and 1 or 31
	end
	return cfg
end

function M.set_site(cfg, site)
	cfg.site = M.sites[site] and site or "red"
	cfg.api_base = M.sites[cfg.site]
	cfg.browsing_level = cfg.site == "com" and 1 or 31
	return cfg.api_base
end

function M.next_site(cfg)
	return cfg.site == "red" and "com" or "red"
end

return M

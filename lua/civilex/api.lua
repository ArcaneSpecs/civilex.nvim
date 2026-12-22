local M = {}

function M.normalize(value)
	if value == vim.NIL then
		return nil
	end
	if type(value) == "table" then
		for k, v in pairs(value) do
			value[k] = M.normalize(v)
		end
	end
	return value
end

local function encode_params(params)
	local parts = {}
	for k, v in pairs(params) do
		if v ~= nil then
			parts[#parts + 1] = k .. "=" .. vim.uri_encode(tostring(v))
		end
	end
	return table.concat(parts, "&")
end

function M.get(base, path, params, cb, api_key)
	local url = base .. path
	local qs = encode_params(params or {})
	if qs ~= "" then
		url = url .. "?" .. qs
	end
	local args = {
		"curl",
		"-fsSL",
		"--max-time",
		"30",
		"-H",
		"Accept: application/json",
		"-H",
		"User-Agent: Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
	}
	if api_key and api_key ~= "" then
		args[#args + 1] = "-H"
		args[#args + 1] = "Authorization: Bearer " .. api_key
	end
	args[#args + 1] = url
	vim.system(args, { text = true }, function(res)
		if res.code ~= 0 then
			vim.notify("civilex: request failed (" .. res.code .. "): " .. (res.stderr or ""):gsub("%s+$", ""), vim.log.levels.WARN)
			cb(nil)
			return
		end
		local ok, data = pcall(vim.json.decode, res.stdout)
		if not ok or type(data) ~= "table" then
			vim.notify("civilex: invalid JSON response", vim.log.levels.WARN)
			cb(nil)
			return
		end
		cb(M.normalize(data))
	end)
end

function M.models(cfg, query, extra, cb)
	local params = {
		limit = cfg.models.limit,
		sort = cfg.models.sort,
		period = cfg.models.period,
		query = query ~= "" and query or nil,
	}
	for k, v in pairs(extra or {}) do
		params[k] = v
	end
	M.get(cfg.api_base, "/api/v1/models", params, cb, cfg.api_key)
end

function M.tags(cfg, cb)
	M.get(cfg.api_base, "/api/v1/tags", { limit = 200 }, cb, cfg.api_key)
end

function M.images_page(cfg, opts, cb)
	local params = {
		limit = opts.limit or cfg.fetch.limit,
		sort = cfg.fetch.sort,
		period = opts.period or cfg.fetch.period,
		browsingLevel = cfg.browsing_level,
		withMeta = true,
		withTags = true,
		modelVersionId = opts.modelVersionId,
		baseModels = opts.baseModels,
		tags = opts.tags,
		cursor = opts.cursor,
	}
	M.get(cfg.api_base, "/api/v1/images", params, cb, cfg.api_key)
end

function M.images(cfg, opts, pages, cb)
	local collected = {}
	local cursor = opts.cursor

	local function next_page(page)
		if page > pages then
			cb(collected, cursor)
			return
		end
		M.images_page(cfg, {
			modelVersionId = opts.modelVersionId,
			baseModels = opts.baseModels,
			tags = opts.tags,
			period = opts.period,
			cursor = cursor,
		}, function(data)
			if not data then
				cb(collected, cursor)
				return
			end
			for _, image in ipairs(data.items or {}) do
				collected[#collected + 1] = image
			end
			cursor = (data.metadata or {}).nextCursor
			if cursor then
				next_page(page + 1)
			else
				cb(collected, nil)
			end
		end)
	end

	next_page(1)
end

function M.thumbnail_url(url, width)
	if type(url) ~= "string" then
		return nil
	end
	width = width or 480
	return url:gsub("/original=true/", "/width=" .. width .. "/")
		:gsub("/width=%d+/", "/width=" .. width .. "/")
end

return M

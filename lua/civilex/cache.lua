local M = {}

local cfg
local inflight = {}
local inflight_full = {}
local UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

function M.setup(config)
	cfg = config
	vim.fn.mkdir(cfg.cache_dir .. "/scopes", "p")
	vim.fn.mkdir(cfg.cache_dir .. "/scopes/red", "p")
	vim.fn.mkdir(cfg.cache_dir .. "/scopes/com", "p")
	vim.fn.mkdir(cfg.cache_dir .. "/thumbs", "p")
	for _, path in ipairs(vim.fn.glob(cfg.cache_dir .. "/thumbs/*.part", false, true)) do
		vim.fn.delete(path)
	end
end

local function scope_path(key)
	return cfg.cache_dir .. "/scopes/" .. key .. ".jsonl"
end

function M.scope_key(site, name)
	return site .. "/b" .. tostring(cfg.browsing_level) .. "-" .. name
end

function M.load(key)
	local entries = {}
	local seen = {}
	local f = io.open(scope_path(key), "r")
	if f then
		for line in f:lines() do
			local ok, entry = pcall(vim.json.decode, line)
			entry = ok and require("civilex.api").normalize(entry) or nil
			if type(entry) == "table" and entry.id and not seen[entry.id] then
				seen[entry.id] = true
				entries[#entries + 1] = entry
			end
		end
		f:close()
	end
	return entries
end

function M.append(key, entries)
	local seen = {}
	for _, existing in ipairs(M.load(key)) do
		seen[existing.id] = true
	end
	local fresh = {}
	for _, entry in ipairs(entries) do
		if not seen[entry.id] then
			seen[entry.id] = true
			fresh[#fresh + 1] = entry
		end
	end
	if #fresh == 0 then
		return 0
	end
	local f = io.open(scope_path(key), "a")
	if f then
		for _, entry in ipairs(fresh) do
			f:write(vim.json.encode(entry) .. "\n")
		end
		f:close()
	end
	return #fresh
end

function M.load_cursor(key)
	local f = io.open(scope_path(key) .. ".cursor", "r")
	if not f then
		return nil
	end
	local cursor = vim.trim(f:read("*a") or "")
	f:close()
	return cursor ~= "" and cursor or nil
end

function M.save_cursor(key, cursor)
	local f = io.open(scope_path(key) .. ".cursor", "w")
	if f then
		f:write(cursor or "")
		f:close()
	end
end

function M.clear()
	for _, pattern in ipairs({ "*.jsonl", "*.cursor" }) do
		for _, path in ipairs(vim.fn.glob(cfg.cache_dir .. "/scopes/*/" .. pattern, false, true)) do
			vim.fn.delete(path)
		end
	end
end

function M.list_scopes()
	local out = {}
	for _, path in ipairs(vim.fn.glob(cfg.cache_dir .. "/scopes/*/*.jsonl", false, true)) do
		local name = path:match("/scopes/(.+)%.jsonl$")
		if name then
			local n = 0
			local f = io.open(path, "r")
			if f then
				for _ in f:lines() do n = n + 1 end
				f:close()
			end
			out[#out+1] = { key = name, text = string.format("%-50s %5d items", name, n), path = path }
		end
	end
	table.sort(out, function(a,b) return a.key < b.key end)
	return out
end

function M.load_all()
	local entries = {}
	local seen = {}
	for _, item in ipairs(M.list_scopes()) do
		for _, entry in ipairs(M.load(item.key)) do
			if entry.id and not seen[entry.id] then
				seen[entry.id] = true
				entries[#entries+1] = entry
			end
		end
	end
	return entries
end

function M.list_scopes()
	local out = {}
	for _, path in ipairs(vim.fn.glob(cfg.cache_dir .. "/scopes/*/*.jsonl", false, true)) do
		local name = path:match("/scopes/(.+)%.jsonl$")
		if name then
			local n = 0
			local f = io.open(path, "r")
			if f then
				for _ in f:lines() do n = n + 1 end
				f:close()
			end
			out[#out+1] = { key = name, text = string.format("%-50s %5d items", name, n), path = path }
		end
	end
	table.sort(out, function(a,b) return a.key < b.key end)
	return out
end

function M.to_entry(image)
	local meta = type(image.meta) == "table" and image.meta or {}
	local prompt = type(meta.prompt) == "string" and vim.trim(meta.prompt) or ""
	if prompt == "" then
		return nil
	end
	local resources = {}
	for _, key in ipairs({ "resources", "additionalResources" }) do
		if type(meta[key]) == "table" then
			for _, res in ipairs(meta[key]) do
				if type(res) == "table" and res.name then
					local weight = res.weight or res.strength or res.strengthClip
					resources[#resources + 1] = {
						name = tostring(res.name),
						type = res.type or "resource",
						weight = type(weight) == "number" and weight or nil,
					}
				end
			end
		end
	end
	for _, res in ipairs(type(meta.civitaiResources) == "table" and meta.civitaiResources or {}) do
		if type(res) == "table" and res.modelVersionId then
			resources[#resources + 1] = {
				name = "modelVersion:" .. tostring(res.modelVersionId),
				type = res.type or "resource",
				weight = type(res.weight) == "number" and res.weight or nil,
			}
		end
	end
	return {
		id = image.id,
		prompt = prompt,
		negative = type(meta.negativePrompt) == "string" and vim.trim(meta.negativePrompt) or "",
		meta = {
			model = meta.Model or meta.model or nil,
			sampler = meta.sampler or meta.sampler_name or nil,
			scheduler = meta.scheduler or nil,
			steps = meta.steps or nil,
			cfg = meta.cfgScale or meta.cfg or nil,
			seed = meta.seed or nil,
			width = meta.width or image.width or nil,
			height = meta.height or image.height or nil,
			clipSkip = meta.clipSkip or nil,
			vaes = meta.vaes or nil,
			resources = resources,
		},
		baseModel = image.baseModel,
		tags = (function()
			if type(image.tags) ~= "table" then
				return nil
			end
			local names = {}
			for _, tag in ipairs(image.tags) do
				if type(tag) == "table" and tag.name then
					names[#names + 1] = tostring(tag.name)
				end
			end
			return #names > 0 and names or nil
		end)(),
		modelVersionIds = image.modelVersionIds,
		url = image.url,
		thumbnail = image.thumbnail,
		postId = image.postId,
		username = image.username,
		likes = (type(image.stats) == "table" and image.stats.likeCount) or 0,
		createdAt = image.createdAt,
	}
end

function M.thumb_path(id, kind)
	local suf = kind == "video" and "-vid3.jpg" or ".jpg"
	return cfg.cache_dir .. "/thumbs/" .. tostring(id) .. suf
end

function M.full_path(id)
	return cfg.cache_dir .. "/thumbs/" .. tostring(id) .. "-full.jpg"
end

function M.valid_image(path)
	local st = vim.loop.fs_stat(path)
	if not st or st.size < 256 then
		return false
	end
	local f = io.open(path, "rb")
	if not f then
		return false
	end
	local head = f:read(12) or ""
	f:close()
	return head:sub(1, 3) == "\255\216\255" or head:sub(1, 2) == "\255\216"
		or head:sub(1, 4) == "\137PNG" or head:sub(1, 4) == "RIFF"
		or head:sub(1, 3) == "GIF"
end

local function is_mp4(path)
	local f = io.open(path, "rb")
	if not f then
		return false
	end
	local h = f:read(8) or ""
	f:close()
	return h:sub(5, 8) == "ftyp"
end

local function download(entry, path, width, callbacks)
	local url = require("civilex.api").thumbnail_url(entry.url, width)
		or (width == 480 and type(entry.thumbnail) == "string" and entry.thumbnail or nil)
	if not url then
		local pending = callbacks[entry.id]
		callbacks[entry.id] = nil
		for _, fn in ipairs(pending or {}) do
			fn(nil)
		end
		return
	end
	local part = path .. ".part"
	vim.loop.fs_unlink(part)
	vim.system({
		"curl", "-fsSL", "--compressed", "--max-time", "25",
		"-H", "User-Agent: " .. UA,
		"-o", part, url,
	}, { text = false }, function(res)
		local ok = res.code == 0 and M.valid_image(part)
		if not ok and res.code == 0 and is_mp4(part) then
			local frame = path .. ".frame.jpg"
			vim.loop.fs_unlink(frame)
			vim.system({
				"ffmpeg", "-y", "-i", part, "-vf", "scale=480:-2", "-frames:v", "1", frame,
			}, { text = false }, function(ff)
				local pending = callbacks[entry.id]
				callbacks[entry.id] = nil
				local fok = ff.code == 0 and M.valid_image(frame)
				vim.loop.fs_unlink(part)
				if fok then
					vim.loop.fs_rename(frame, path)
				else
					vim.loop.fs_unlink(frame)
				end
				for _, fn in ipairs(pending or {}) do
					fn(fok and path or nil)
				end
			end)
			return
		end
		local pending = callbacks[entry.id]
		callbacks[entry.id] = nil
		if ok then
			vim.loop.fs_rename(part, path)
		else
			vim.loop.fs_unlink(part)
		end
		for _, fn in ipairs(pending or {}) do
			fn(ok and path or nil)
		end
	end)
end

local function ensure(entry, path, width, callbacks, cb)
	if M.valid_image(path) then
		cb(path)
		return
	end
	vim.loop.fs_unlink(path)
	if callbacks[entry.id] then
		callbacks[entry.id][#callbacks[entry.id] + 1] = cb
		return
	end
	callbacks[entry.id] = { cb }
	download(entry, path, width, callbacks)
end

function M.ensure_thumb(entry, cb)
	local kind = (type(entry.url) == "string" and (entry.url:match("%.mp4") or entry.url:match("%.webm") or entry.url:match("%.mov"))) and "video" or nil
	ensure(entry, M.thumb_path(entry.id, kind), 480, inflight, cb)
end

function M.ensure_full(entry, cb)
	ensure(entry, M.full_path(entry.id), 1024, inflight_full, cb)
end

return M

local M = {}

local api = require("civilex.api")
local cache = require("civilex.cache")
local config = require("civilex.config")

local hl_ns = vim.api.nvim_create_namespace("civilex_hl")
local spinner_frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

vim.api.nvim_set_hl(0, "CivilexTitle", { default = true, bold = true, fg = "#ffd700" })
vim.api.nvim_set_hl(0, "CivilexLabel", { default = true, bold = true, fg = "#7aa2f7" })
vim.api.nvim_set_hl(0, "CivilexSelected", { default = true, bold = true, fg = "#ffd700" })
vim.api.nvim_set_hl(0, "CivilexDim", { default = true, fg = "#6c6f93" })
vim.api.nvim_set_hl(0, "CivilexBar", { default = true, fg = "#9ece6a" })
vim.api.nvim_set_hl(0, "CivilexIcon", { default = true, bold = true, fg = "#bb9af7" })
vim.api.nvim_set_hl(0, "CivilexValue", { default = true, fg = "#7dcfff" })
vim.api.nvim_set_hl(0, "CivilexPrompt", { default = true, fg = "#c0caf5" })
vim.api.nvim_set_hl(0, "CivilexNegative", { default = true, fg = "#f7768e" })
vim.api.nvim_set_hl(0, "CivilexLike", { default = true, fg = "#f7768e" })
vim.api.nvim_set_hl(0, "CivilexModel", { default = true, fg = "#9ece6a" })
vim.api.nvim_set_hl(0, "CivilexGen", { default = true, fg = "#7dcfff" })
vim.api.nvim_set_hl(0, "CivilexTag", { default = true, fg = "#ff9e64" })
vim.api.nvim_set_hl(0, "CivilexSource", { default = true, fg = "#bb9af7" })

M.state = {
	active = false,
	cfg = nil,
	mode = "gallery",
	thumbnails = true,
	input = false,
	input_prefix = "",
	input_restore = "",
	all_entries = {},
	entries = {},
	menu_items = {},
	menu_title = "",
	title = "Civitai Prompts",
	scope_opts = {},
	scope_key = nil,
	search_opts = nil,
	search_goal = 0,
	query = "",
	next_cursor = nil,
	selected = 1,
	page_start = 1,
	filter = "",
	origin_buf = nil,
	origin_win = nil,
	origin_cursor = nil,
	gallery_buf = nil,
	gallery_win = nil,
	details_buf = nil,
	details_win = nil,
	gallery_cfg = nil,
	thumb_wins = {},
	geometry = {},
	rendered_sig = nil,
	spinner_timer = nil,
	spinner_i = 1,
	details_scroll = 0,
	preview_win = nil,
	preview_buf = nil,
	preview_return_win = nil,
	preview_entry = nil,
	menu_return = nil,
	model_sort = nil,
	menu_query = "",
	last_model = nil,
	base_model = nil,
	augroup = nil,
}

M.session = nil

local function stop_spinner()
	local s = M.state
	if s.spinner_timer then
		pcall(function()
			s.spinner_timer:stop()
		end)
		pcall(function()
			s.spinner_timer:close()
		end)
		s.spinner_timer = nil
	end
end

local function start_spinner()
	local s = M.state
	if s.spinner_timer then
		return
	end
	local uv = vim.uv or vim.loop
	local t = uv.new_timer()
	s.spinner_timer = t
	t:start(
		120,
		120,
		vim.schedule_wrap(function()
			if not s.active or not s.gallery_buf or not vim.api.nvim_buf_is_valid(s.gallery_buf) then
				stop_spinner()
				return
			end
			if not s.loading then
				return
			end
			s.spinner_i = ((s.spinner_i or 1) % #spinner_frames) + 1
			if s.input then
				return
			end
			pcall(function()
				local line = (function()
					local count = s.mode == "gallery" and #(s.entries or {}) or #(s.menu_items or {})
					local name = s.mode == "gallery" and (s.title or "") or (s.menu_title or "")
					local model = ""
					if s.base_model and s.base_model ~= "" then
						model = "  ·  base: " .. s.base_model
					end
					local l =
						string.format(" ◈ %s%s  ·  %d items", (name:gsub("%%s+", " ")):sub(1, 36), model, count)
					local frame = spinner_frames[s.spinner_i or 1] or "…"
					l = l .. "  " .. frame .. " " .. (s.loading or "")
					return l
				end)()
				vim.bo[s.gallery_buf].modifiable = true
				vim.api.nvim_buf_set_lines(s.gallery_buf, 0, 1, false, { line })
				vim.bo[s.gallery_buf].modifiable = false
				vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, 1)
				local endcol = #line
				vim.api.nvim_buf_set_extmark(
					s.gallery_buf,
					hl_ns,
					0,
					0,
					{ end_row = 0, end_col = endcol, hl_group = "CivilexTitle" }
				)
				pcall(update_title)
			end)
		end)
	)
end

local function set_lines(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

local function wrap_lines(text, width)
	width = tonumber(width) or 76
	local lines = {}
	for paragraph in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
		local line = ""
		for word in paragraph:gmatch("%S+") do
			if #line > 0 and #line + #word + 1 > width then
				lines[#lines + 1] = line
				line = word
			else
				line = line == "" and word or (line .. " " .. word)
			end
		end
		lines[#lines + 1] = line
	end
	return lines
end

local function short(text, max)
	text = (text or ""):gsub("%s+", " ")
	if #text > max then
		return text:sub(1, max - 1) .. "…"
	end
	return text
end

local function title_line()
	local s = M.state
	local count = s.mode == "gallery" and #s.entries or #s.menu_items
	local name = s.mode == "gallery" and s.title or s.menu_title
	local model = ""
	if s.base_model and s.base_model ~= "" then
		model = "  ·  base: " .. s.base_model
	end
	local line = string.format(" ◈ %s%s  ·  %d items", short(name, 36), model, count)
	if s.loading then
		local frame = spinner_frames[s.spinner_i or 1] or "…"
		line = line .. "  " .. frame .. " " .. s.loading
	end
	return line
end

local function bar_line()
	local s = M.state
	if s.input then
		return s.input_prefix .. s.filter
	end
	if s.mode == "models" then
		return " ⌕ model query (Enter to search, S sort)"
	elseif s.mode == "tags" then
		return " ⌕ filter tags"
	elseif not s.thumbnails then
		return " ⌕ / filter loaded list (Enter to apply)"
	end
	return " ❯ "
end

local function hints_line()
	return " <CR> Insert  N Neg  Y Copy  o Post  x List  <Tab> Image  / Search  v Similar  V SimilarAll  m Base  M Models  s Sort  t Site  c Cache  <Esc> Back  q Quit"
end

local function detail_headers()
	local s = M.state
	local count = s.mode == "gallery" and #s.entries or #s.menu_items
	local head = string.format(" ✦ %s  ·  ♥ %d", short(s.mode == "gallery" and s.title or s.menu_title, 38), count)
	if s.loading then
		head = head .. "  ·  " .. s.loading
	end
	return {
		head,
	}
end

local function compute_geometry()
	local s = M.state
	local ui = s.cfg.ui
	local win_w = vim.api.nvim_win_get_width(s.gallery_win)
	local win_h = vim.api.nvim_win_get_height(s.gallery_win)
	local cols = math.max(1, math.floor((win_w - 2) / (ui.thumb_width + ui.cell_gap)))
	local cell_h = ui.thumb_height + 2
	local rows = math.max(1, math.floor((win_h - 4) / cell_h))
	return {
		cols = cols,
		rows = rows,
		cell_h = cell_h,
		visible = cols * rows,
		thumb_width = ui.thumb_width,
		thumb_height = ui.thumb_height,
		cell_gap = ui.cell_gap,
	}
end

local function highlight_range(buf, row, col_start, col_end, group)
	local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
	col_start = math.min(col_start, #line)
	col_end = math.min(col_end, #line)
	if col_end <= col_start then
		return
	end
	vim.api.nvim_buf_set_extmark(buf, hl_ns, row, col_start, {
		end_row = row,
		end_col = col_end,
		hl_group = group,
	})
end

local function thumb_config(i)
	local s = M.state
	local g = s.geometry
	local base = s.gallery_cfg
	local selected = (s.page_start + i) == s.selected
	local row = base.row + 2 + math.floor(i / g.cols) * g.cell_h
	local col = base.col + 1 + (i % g.cols) * (g.thumb_width + g.cell_gap)
	return {
		relative = "editor",
		width = g.thumb_width,
		height = g.thumb_height,
		row = row,
		col = col,
		border = selected and "rounded" or "none",
		style = "minimal",
		zindex = (base.zindex or 50) + (selected and 11 or 10),
		focusable = false,
	}
end

local function clear_thumbs()
	local s = M.state
	for _, thumb in ipairs(s.thumb_wins or {}) do
		if thumb.buf and vim.api.nvim_buf_is_valid(thumb.buf) then
			pcall(function()
				require("snacks").image.placement.clean(thumb.buf)
			end)
		end
		if thumb.win and vim.api.nvim_win_is_valid(thumb.win) then
			vim.api.nvim_win_close(thumb.win, true)
		end
	end
	s.thumb_wins = {}
	s.rendered_sig = nil
end

local dim_cache = {}

local function read_u16_be(s, i)
	local a, b = s:byte(i, i + 1)
	if not a or not b then return nil end
	return a * 256 + b
end

local function jpeg_dims(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local data = f:read(65536) or ""
	f:close()
	if data:sub(1, 2) ~= "\xff\xd8" then return nil end
	local i = 3
	while i < #data - 8 do
		if data:byte(i) ~= 0xff then
			i = i + 1
		else
			local marker = data:byte(i + 1)
			if not marker then break end
			if marker == 0xC0 or marker == 0xC1 or marker == 0xC2 then
				local h = read_u16_be(data, i + 5)
				local w = read_u16_be(data, i + 7)
				if w and h and w > 0 and h > 0 then return { width = w, height = h } end
				return nil
			elseif marker == 0xD8 or marker == 0xD9 or (marker >= 0xD0 and marker <= 0xD7) then
				i = i + 2
			else
				local len = read_u16_be(data, i + 2)
				if not len or len < 2 then break end
				i = i + 2 + len
			end
		end
	end
end

local function png_dims(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local h = f:read(24)
	f:close()
	if not h or h:sub(1, 8) ~= "\137PNG\r\n\26\n" then return nil end
	local w = h:byte(17) * 16777216 + h:byte(18) * 65536 + h:byte(19) * 256 + h:byte(20)
	local hh = h:byte(21) * 16777216 + h:byte(22) * 65536 + h:byte(23) * 256 + h:byte(24)
	if w > 0 and hh > 0 then return { width = w, height = hh } end
end

local function img_dims(path)
	if dim_cache[path] then return dim_cache[path] end
	local d = jpeg_dims(path) or png_dims(path)
	if not d then
		local out = vim.fn.system({ "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0:s=x", path })
		local w, h = tostring(out):match("(%d+)x(%d+)")
		if not w then
			out = vim.fn.system({ "identify", "-format", "%w %h", path .. "[0]" })
			w, h = tostring(out):match("(%d+)%s+(%d+)")
		end
		if w and h then d = { width = tonumber(w), height = tonumber(h) } end
	end
	if d then dim_cache[path] = d end
	return d
end

local function fit_to_cells(img_w, img_h, max_w, max_h)
	local term_ok, term = pcall(function() return require("snacks.image.terminal").size() end)
	local cell_w = (term_ok and term and term.cell_width) or 9
	local cell_h = (term_ok and term and term.cell_height) or 18
	local target = (img_w / img_h) / (cell_w / cell_h)
	local w, h = max_w, max_h
	if (w / h) > target then
		w = math.max(1, math.floor(h * target + 0.5))
	else
		h = math.max(1, math.floor(w / target + 0.5))
	end
	return w, h
end

local function place_thumb(buf, path, tries)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local g = M.state.geometry
	local ok = pcall(function()
		local size = img_dims(path)
		local opts = {
			width = g.thumb_width,
			height = g.thumb_height,
		}
		if size and size.width > 0 and size.height > 0 then
			local w, h = fit_to_cells(size.width, size.height, g.thumb_width, g.thumb_height)
			opts.width = w
			opts.height = h
			opts.info = { size = size, dpi = { width = 96, height = 96 } }
		end
		local lines = {}
		for _ = 1, g.thumb_height do lines[#lines + 1] = "" end
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false
		require("snacks").image.placement.new(buf, path, opts)
	end)
	if not ok and (tries or 0) < 1 then
		vim.defer_fn(function()
			place_thumb(buf, path, (tries or 0) + 1)
		end, 80)
	end
end

local function create_thumb(i, entry)
	local s = M.state
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	local g = M.state.geometry
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn["repeat"]({ "" }, g.thumb_height))
	vim.bo[buf].modifiable = false
	local win = vim.api.nvim_open_win(buf, false, thumb_config(i))
	s.thumb_wins[i + 1] = { win = win, buf = buf, id = entry.id }
	cache.ensure_thumb(entry, function(loaded)
		if loaded then
			vim.schedule(function()
				if
					s.active
					and s.thumbnails
					and vim.api.nvim_buf_is_valid(buf)
					and s.thumb_wins[i + 1]
					and s.thumb_wins[i + 1].id == entry.id
				then
					place_thumb(buf, loaded)
				end
			end)
		end
	end)
end

local function sync_thumb_selection()
	local s = M.state
	for i, thumb in ipairs(s.thumb_wins or {}) do
		if thumb.win and vim.api.nvim_win_is_valid(thumb.win) then
			pcall(vim.api.nvim_win_set_config, thumb.win, thumb_config(i - 1))
		end
	end
end

local function highlights_bar(lines)
	local s = M.state
	local n = #lines
	highlight_range(s.gallery_buf, 0, 0, #(lines[1] or ""), "CivilexTitle")
	highlight_range(s.gallery_buf, n - 2, 0, #(lines[n - 1] or ""), "CivilexDim")
	highlight_range(s.gallery_buf, n - 1, 0, #(lines[n] or ""), "CivilexBar")
end

local function update_title()
	local s = M.state
	local auth = s.cfg.api_key and s.cfg.api_key ~= "" and "key" or "anon"
	pcall(vim.api.nvim_win_set_config, s.gallery_win, {
		title = " Civilex · " .. short(s.title, 40) .. " · " .. s.cfg.site .. " · " .. auth .. " ",
		title_pos = "center",
	})
end

local function footer(lines)
	lines[#lines + 1] = hints_line()
	lines[#lines + 1] = bar_line()
end

local function render_menu()
	local s = M.state
	s.geometry = compute_geometry()
	local lines = { title_line(), "" }
	local visible = s.geometry.visible
	for i, item in ipairs(s.menu_items) do
		if i >= s.page_start and i < s.page_start + visible then
			lines[#lines + 1] = string.format("  %4d  %s", i, item.text)
		end
	end
	footer(lines)
	set_lines(s.gallery_buf, lines)
	vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
	highlights_bar(lines)
	local row = 3 + (s.selected - s.page_start)
	if row <= #lines - 2 then
		highlight_range(s.gallery_buf, row - 1, 0, #(lines[row] or ""), "CivilexSelected")
		vim.api.nvim_win_set_cursor(s.gallery_win, { row, 0 })
	end
end

local function render_gallery()
	local s = M.state
	if not s.active or s.input then
		return
	end
	update_title()
	if s.mode ~= "gallery" then
		clear_thumbs()
		s.rendered_sig = nil
		render_menu()
		return
	end
	s.geometry = compute_geometry()
	local g = s.geometry
	local ids = { s.mode, tostring(s.thumbnails), tostring(s.page_start), tostring(g.cols), tostring(g.rows) }
	for i = 0, g.visible - 1 do
		local entry = s.entries[s.page_start + i]
		ids[#ids + 1] = entry and tostring(entry.id) or ""
	end
	local sig = table.concat(ids, ":")
	if sig == s.rendered_sig then
		local lines = vim.api.nvim_buf_get_lines(s.gallery_buf, 0, -1, false)
		lines[1] = title_line()
		lines[#lines - 1] = hints_line()
		lines[#lines] = bar_line()
		set_lines(s.gallery_buf, lines)
		vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
		highlights_bar(lines)
		return
	end
	clear_thumbs()
	s.rendered_sig = sig
	local lines = { title_line() }

	if not s.thumbnails or not require("snacks").image.supports_terminal() then
		for i, entry in ipairs(s.entries) do
			if i >= s.page_start and i < s.page_start + g.visible then
				lines[#lines + 1] = string.format(
					"%4d  ♥%-6d  %-14s  %s",
					i,
					entry.likes,
					short(entry.baseModel, 14),
					short(entry.prompt, 100)
				)
			end
		end
		footer(lines)
		set_lines(s.gallery_buf, lines)
		vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
		highlights_bar(lines)
		local row = 2 + (s.selected - s.page_start)
		if row <= #lines - 2 then
			highlight_range(s.gallery_buf, row - 1, 0, #(lines[row] or ""), "CivilexSelected")
			vim.api.nvim_win_set_cursor(s.gallery_win, { row, 0 })
		end
		return
	end

	for i = 1, g.rows * g.cell_h do
		lines[#lines + 1] = ""
	end
	footer(lines)
	set_lines(s.gallery_buf, lines)
	vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
	highlights_bar(lines)
	vim.api.nvim_win_set_cursor(s.gallery_win, { #lines - 1, 0 })

	for i = 0, g.visible - 1 do
		local entry = s.entries[s.page_start + i]
		if entry then
			create_thumb(i, entry)
		end
	end
end

local render_details

local function update_selection()
	local s = M.state
	local list = s.mode == "gallery" and s.entries or s.menu_items
	if #list == 0 then
		return
	end
	s.details_scroll = 0
	local visible = s.geometry.visible or 1
	local page_start = math.floor((s.selected - 1) / visible) * visible + 1
	if page_start ~= s.page_start then
		s.page_start = page_start
		render_gallery()
	else
		local lines = vim.api.nvim_buf_get_lines(s.gallery_buf, 0, -1, false)
		vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
		highlights_bar(lines)
		if s.mode ~= "gallery" or not s.thumbnails or not require("snacks").image.supports_terminal() then
			local row = (s.mode == "gallery" and 2 or 3) + (s.selected - s.page_start)
			if row <= #lines - 2 then
				highlight_range(s.gallery_buf, row - 1, 0, #(lines[row] or ""), "CivilexSelected")
				vim.api.nvim_win_set_cursor(s.gallery_win, { row, 0 })
			end
		else
			sync_thumb_selection()
		end
	end
	render_details()
end

render_details = function()
	local s = M.state
	if not s.active or s.input then
		return
	end
	local lines = detail_headers()
	lines[#lines + 1] = ""
	local marks = {}
	local function mark(row, start, stop, group)
		marks[#marks + 1] = { row, start, stop, group }
	end
	local function section(icon, name, icon_hl, label_hl)
		local row = #lines
		lines[#lines + 1] = " " .. icon .. " " .. name
		local text = lines[row + 1]
		lines[#lines + 1] = ""
		mark(row, 1, 1 + #icon, icon_hl or "CivilexIcon")
		mark(row, 2 + #icon, #text, label_hl or "CivilexLabel")
	end
	local function field(label, value, value_hl)
		local row = #lines
		lines[#lines + 1] = string.format("  %-12s %s", label .. ":", tostring(value))
		mark(row, 2, 2 + #label + 1, "CivilexLabel")
		mark(row, 2 + #label + 2, #(lines[row + 1] or ""), value_hl or "CivilexValue")
	end
	local function body(text, hl)
		local start = #lines
		vim.list_extend(lines, wrap_lines(text, 76))
		for row = start, #lines - 1 do
			mark(row, 0, #(lines[row + 1] or ""), hl)
		end
	end

	if s.mode == "models" or s.mode == "tags" then
		section("◈", s.menu_title:upper())
		local item = s.menu_items[s.selected]
		if item then
			if item.model then
				local model, version = item.model, item.version
				field("Name", item.text)
				field("Type", model.type or "")
				field("Base", version.baseModel or "")
				if version.trainedWords and #version.trainedWords > 0 then
					field("Trained", table.concat(version.trainedWords, ", "))
				end
				lines[#lines + 1] = ""
				body((version.description or model.description or ""):gsub("<[^>]+>", ""), "CivilexDim")
			else
				field("Tag", item.text)
				if item.link then
					field("Link", item.link)
				end
			end
		end
	else
		local entry = s.entries[s.selected]
		if not entry then
			lines[#lines + 1] = "  No prompt selected."
			mark(3, 0, #(lines[4] or ""), "CivilexDim")
		else
			section("✦", "PROMPT", "CivilexIcon", "CivilexLabel")
			body(entry.prompt, "CivilexPrompt")

			if entry.negative and entry.negative ~= "" then
				lines[#lines + 1] = ""
				section("⊘", "NEGATIVE PROMPT", "CivilexNegative", "CivilexNegative")
				body(entry.negative, "CivilexNegative")
			end

			local meta = entry.meta or {}
			local models, loras = {}, {}
			for _, res in ipairs(meta.resources or {}) do
				local weight = res.weight and string.format(" (%.2g)", res.weight) or ""
				local line = (res.type == "lora" and "  ◆ " or "  ◈ ") .. res.name .. weight
				if res.type == "lora" then
					loras[#loras + 1] = line
				elseif res.type ~= "upscaler" then
					models[#models + 1] = line
				end
			end
			if #models > 0 or #loras > 0 then
				lines[#lines + 1] = ""
				section("◈", "MODELS")
				local start = #lines
				vim.list_extend(lines, models)
				for row = start, #lines - 1 do
					mark(row, 2, 3, "CivilexIcon")
					mark(row, 3, #(lines[row + 1] or ""), "CivilexValue")
				end
				if #loras > 0 then
					lines[#lines + 1] = ""
					section("◆", "LORAS", "CivilexModel", "CivilexModel")
					start = #lines
					vim.list_extend(lines, loras)
					for row = start, #lines - 1 do
						mark(row, 2, 3, "CivilexIcon")
						mark(row, 3, #(lines[row + 1] or ""), "CivilexModel")
					end
				end
			end

			lines[#lines + 1] = ""
			section("⚙", "GENERATION", "CivilexGen", "CivilexGen")
			for _, item in ipairs({
				{ "Base model", entry.baseModel },
				{ "Model", meta.model },
				{ "Sampler", meta.sampler },
				{ "Scheduler", meta.scheduler },
				{ "Steps", meta.steps },
				{ "CFG", meta.cfg },
				{ "Seed", meta.seed },
				{
					"Size",
					(type(meta.width) == "number" or type(meta.width) == "string")
							and (type(meta.height) == "number" or type(meta.height) == "string")
							and (tostring(meta.width) .. "x" .. tostring(meta.height))
						or nil,
				},
				{ "Clip skip", meta.clipSkip },
				{ "VAE", type(meta.vaes) == "table" and #meta.vaes > 0 and table.concat(meta.vaes, ", ") or nil },
			}) do
				if item[2] ~= nil then
					field(item[1], item[2], "CivilexGen")
				end
			end

			if type(entry.tags) == "table" and #entry.tags > 0 then
				lines[#lines + 1] = ""
				section("#", "TAGS", "CivilexTag", "CivilexTag")
				local w = 76
				pcall(function()
					if s.details_win and vim.api.nvim_win_is_valid(s.details_win) then
						w = math.max(20, vim.api.nvim_win_get_width(s.details_win) - 4)
					end
				end)
				for _, tline in ipairs(wrap_lines(table.concat(entry.tags, ", "), w)) do
					lines[#lines + 1] = "  " .. tline
					mark(#lines - 1, 2, #(lines[#lines] or ""), "CivilexTag")
				end
			end

			lines[#lines + 1] = ""
			section("◉", "SOURCE", "CivilexSource", "CivilexSource")
			field("Likes", "♥ " .. tostring(entry.likes), "CivilexLike")
			field("Author", entry.username or "unknown")
			field("Created", entry.createdAt or "unknown")
			field("Post", s.cfg.api_base .. "/posts/" .. tostring(entry.postId or entry.id))
		end
	end

	set_lines(s.details_buf, lines)
	vim.api.nvim_buf_clear_namespace(s.details_buf, hl_ns, 0, -1)
	highlight_range(s.details_buf, 0, 0, #(lines[1] or ""), "CivilexBar")
	highlight_range(s.details_buf, 1, 0, #(lines[2] or ""), "CivilexDim")
	for _, m in ipairs(marks) do
		highlight_range(s.details_buf, m[1], m[2], m[3], m[4])
	end
	local top = math.max(1, math.min((s.details_scroll or 0) + 1, #lines))
	pcall(vim.api.nvim_win_set_cursor, s.details_win, { top, 0 })
end

local function current_entry()
	return M.state.mode == "gallery" and M.state.entries[M.state.selected] or nil
end

local function move(delta)
	local s = M.state
	local list = s.mode == "gallery" and s.entries or s.menu_items
	if #list == 0 then
		return
	end
	s.selected = math.max(1, math.min(#list, s.selected + delta))
	update_selection()
	if s.mode == "gallery" and s.next_cursor and not s.loading then
		local remaining = #s.entries - s.selected
		if remaining <= (s.geometry.visible or 8) then
			M.actions.load_more()
		end
	end
end

local function insert_text(text)
	local s = M.state
	if not text or text == "" then
		return
	end
	local buf, cursor = s.origin_buf, s.origin_cursor
	M.close()
	vim.schedule(function()
		if not buf or not vim.api.nvim_buf_is_valid(buf) then
			vim.fn.setreg("+", text)
			vim.notify("civilex: target buffer is gone; copied to clipboard", vim.log.levels.WARN)
			return
		end
		local lines = vim.split(text, "\n")
		local row = math.min(cursor[1] - 1, math.max(0, vim.api.nvim_buf_line_count(buf) - 1))
		local col = cursor[2]
		vim.api.nvim_buf_set_text(buf, row, col, row, col, lines)
		local win = vim.fn.bufwinid(buf)
		if win ~= -1 then
			vim.api.nvim_win_set_cursor(win, { row + #lines, #lines[#lines] })
		end
	end)
end

local function finish_input()
	local s = M.state
	local row = vim.api.nvim_buf_line_count(s.gallery_buf) - 1
	local line = vim.api.nvim_buf_get_lines(s.gallery_buf, row, row + 1, false)[1] or ""
	local query = vim.trim(line:sub(#s.input_prefix + 1))
	s.input = false
	vim.cmd("stopinsert")
	vim.bo[s.gallery_buf].modifiable = false
	vim.bo[s.gallery_buf].modified = false
	return query
end

local function guard_input()
	local s = M.state
	if not s.active or not s.input or not vim.api.nvim_win_is_valid(s.gallery_win) then
		return
	end
	local row = vim.api.nvim_buf_line_count(s.gallery_buf) - 1
	local line = vim.api.nvim_buf_get_lines(s.gallery_buf, row, row + 1, false)[1] or ""
	local prefix = s.input_prefix
	local min = #prefix
	local cur = vim.api.nvim_win_get_cursor(s.gallery_win)
	local col = cur[2]
	local overlap = 0
	for k = math.min(min, #line), 1, -1 do
		if prefix:sub(1, k) == line:sub(1, k) then
			overlap = k
			break
		end
	end
	local rest = line:sub(overlap + 1)
	if overlap ~= min or col < min then
		vim.bo[s.gallery_buf].modifiable = true
		vim.api.nvim_buf_set_lines(s.gallery_buf, row, row + 1, false, { prefix .. rest })
		vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
		highlights_bar(vim.api.nvim_buf_get_lines(s.gallery_buf, 0, -1, false))
		vim.api.nvim_win_set_cursor(s.gallery_win, { row + 1, math.max(min, min + col - overlap) })
	end
end

local function start_input(prefix)
	local s = M.state
	if not (s.gallery_win and vim.api.nvim_win_is_valid(s.gallery_win)) then
		return
	end
	if vim.api.nvim_get_current_win() ~= s.gallery_win then
		vim.api.nvim_set_current_win(s.gallery_win)
	end
	s.input = true
	s.input_prefix = prefix
	s.input_restore = s.filter
	local row = vim.api.nvim_buf_line_count(s.gallery_buf) - 1
	local text = prefix .. s.filter
	vim.bo[s.gallery_buf].modifiable = true
	vim.api.nvim_buf_set_lines(s.gallery_buf, row, row + 1, false, { text })
	vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
	highlights_bar(vim.api.nvim_buf_get_lines(s.gallery_buf, 0, -1, false))
	vim.api.nvim_win_set_cursor(s.gallery_win, { row + 1, #text })
	vim.schedule(function()
		if s.active and s.input and vim.api.nvim_win_is_valid(s.gallery_win) then
			if vim.api.nvim_get_current_win() ~= s.gallery_win then
				pcall(vim.api.nvim_set_current_win, s.gallery_win)
			end
			vim.api.nvim_win_set_cursor(s.gallery_win, { row + 1, #text })
			vim.cmd("startinsert!")
		end
	end)
end

local function prompt_matches(entry, words, base_model)
	if base_model and base_model ~= "" then
		local eb = (entry.baseModel or ""):lower()
		if not eb:find(base_model:lower(), 1, true) then
			return false
		end
	end
	local text = (entry.prompt or "")
		.. " "
		.. (entry.negative or "")
		.. " "
		.. (entry.baseModel or "")
		.. " "
		.. (entry.meta and entry.meta.model or "")
		.. " "
		.. table.concat(entry.tags or {}, " ")
	text = text:lower()
	for _, word in ipairs(words) do
		if not text:find(word, 1, true) then
			return false
		end
	end
	return true
end

local function match_words(s)
	local words = {}
	for word in (s.filter or ""):gmatch("%S+") do
		words[#words + 1] = word:lower()
	end
	return words
end

local function search_cache_entries(opts)
	local out = {}
	for _, entry in ipairs(cache.load(opts.key)) do
		if prompt_matches(entry, opts.words, opts.base_model) then
			out[#out + 1] = entry
		end
	end
	return out
end

local function update_entries()
	local s = M.state
	local words = match_words(s)
	local base = s.base_model
	if words[1] or (base and base ~= "") then
		local out = {}
		for _, entry in ipairs(s.all_entries or {}) do
			if prompt_matches(entry, words, base) then
				out[#out + 1] = entry
			end
		end
		s.entries = out
	else
		s.entries = s.all_entries
	end
	if #s.entries > 0 then
		s.selected = math.min(math.max(1, s.selected), #s.entries)
	end
	render_gallery()
	render_details()
end

local function scan_search_page(opts, cb, retry)
	local s = M.state
	api.images_page(
		s.cfg,
		{ cursor = opts.cursor, period = opts.period, limit = opts.limit, baseModels = opts.base_model },
		function(data)
			if not data then
				if (retry or 0) < 2 then
					vim.defer_fn(function()
						scan_search_page(opts, cb, (retry or 0) + 1)
					end, 1000 * ((retry or 0) + 1))
				else
					cb(nil, true)
				end
				return
			end
			local matches = {}
			for _, image in ipairs(data.items or {}) do
				local entry = cache.to_entry(image)
				if
					entry
					and entry.likes >= s.cfg.fetch.min_likes
					and prompt_matches(entry, opts.words, opts.base_model)
				then
					matches[#matches + 1] = entry
				end
			end
			cache.append(opts.key, matches)
			cb((data.metadata or {}).nextCursor, false)
		end
	)
end

local function continue_search()
	local s = M.state
	local opts = s.search_opts
	if not opts or s.loading then
		return
	end
	s.token = (s.token or 0) + 1
	local token = s.token
	s.loading = "searching…"
	update_entries()

	local function step()
		if not s.active or s.token ~= token then
			return
		end
		if #s.all_entries >= s.search_goal then
			s.loading = nil
			s.next_cursor = opts.cursor
			update_entries()
			return
		end
		scan_search_page(opts, function(next_cursor, failed)
			if not s.active or s.token ~= token then
				return
			end
			if failed then
				vim.schedule(function()
					if s.active and s.token == token then
						s.loading = nil
						s.next_cursor = opts.cursor
						update_entries()
						vim.notify("civilex: search stopped after API error", vim.log.levels.WARN)
					end
				end)
				return
			end
			if not next_cursor then
				vim.schedule(function()
					if s.active and s.token == token then
						s.loading = nil
						s.next_cursor = nil
						opts.cursor = nil
						update_entries()
					end
				end)
				return
			end
			cache.save_cursor(opts.key, next_cursor)
			opts.cursor = next_cursor
			vim.schedule(function()
				if not s.active or s.token ~= token then
					return
				end
				s.next_cursor = next_cursor
				s.all_entries = search_cache_entries(opts)
				if #s.all_entries >= s.search_goal then
					s.loading = nil
				end
				update_entries()
				if s.loading then
					vim.defer_fn(step, 40)
				end
			end)
		end)
	end
	step()
end

local function search_keywords(query)
	local s = M.state
	local words = {}
	for word in (query or ""):lower():gmatch("%S+") do
		words[#words + 1] = word
	end
	local base = s.base_model or ""
	if #words == 0 and base == "" then
		M.actions.apply_filter("")
		return
	end
	local label = query ~= "" and query or ("base:" .. base)
	local key = cache.scope_key(
		s.cfg.site,
		"search-"
			.. (
				(label .. "-" .. base .. "-" .. (s.cfg.fetch.period or "") .. "-" .. (s.cfg.fetch.sort or ""))
					:lower()
					:gsub("[^%w]+", "-")
			)
	)
	local opts = {
		words = words,
		base_model = base ~= "" and base or nil,
		key = key,
		cursor = cache.load_cursor(key),
		period = s.cfg.fetch.period,
		limit = s.cfg.fetch.search_limit,
	}
	s.token = (s.token or 0) + 1
	s.mode = "gallery"
	s.scope_opts = {}
	s.scope_key = key
	s.search_opts = opts
	s.query = query
	s.title = query ~= "" and ("Civilex: " .. query) or ("Civilex: " .. base)
	s.next_cursor = opts.cursor
	s.all_entries = search_cache_entries(opts)
	s.search_goal = math.max(s.cfg.fetch.search_target, s.geometry.visible * 2)
	if #s.all_entries < s.search_goal then
		local msg = query ~= "" and ('civilex: searching "' .. query .. '"')
			or ("civilex: searching base model " .. base)
		if base ~= "" and query ~= "" then
			msg = msg .. " (base: " .. base .. ")"
		end
		vim.notify(msg .. " on " .. s.cfg.api_base .. "…", vim.log.levels.INFO)
		continue_search()
	else
		s.loading = nil
		update_entries()
	end
end

local function fetch_scope(opts, key, title)
	local s = M.state
	s.token = (s.token or 0) + 1
	local token = s.token
	s.loading = "loading…"
	s.scope_opts = opts or {}
	s.scope_key = key
	s.search_opts = nil
	s.query = ""
	s.title = title
	s.mode = "gallery"
	s.all_entries = cache.load(key)
	M.actions.apply_filter(s.filter)
	vim.notify("civilex: fetching " .. title .. " from " .. s.cfg.api_base .. "…", vim.log.levels.INFO)
	local cursor = nil
	local page = 0
	local function step()
		if not s.active or s.token ~= token then
			return
		end
		page = page + 1
		if page > (s.cfg.fetch.pages or 1) then
			s.loading = nil
			update_entries()
			return
		end
		local req = vim.tbl_extend("force", {}, s.scope_opts)
		req.cursor = cursor
		api.images_page(s.cfg, req, function(data)
			if not s.active or s.token ~= token then
				return
			end
			local entries = {}
			for _, image in ipairs((data and data.items) or {}) do
				local entry = cache.to_entry(image)
				if entry and entry.likes >= s.cfg.fetch.min_likes then
					entries[#entries + 1] = entry
				end
			end
			if s.scope_key then
				cache.append(s.scope_key, entries)
				cache.save_cursor(s.scope_key, (data and data.metadata or {}).nextCursor)
			end
			cursor = (data and data.metadata or {}).nextCursor
			vim.schedule(function()
				if not s.active or s.token ~= token then
					return
				end
				s.next_cursor = cursor
				s.all_entries = s.scope_key and cache.load(s.scope_key) or s.all_entries
				update_entries()
				if cursor and page < (s.cfg.fetch.pages or 1) then
					vim.defer_fn(step, 20)
				else
					s.loading = nil
					update_entries()
				end
			end)
		end)
	end
	step()
end

local function set_menu(mode, items, title)
	local s = M.state
	s.mode = mode
	s.menu_items = items
	s.menu_title = title
	s.selected = 1
	s.page_start = 1
	render_gallery()
	render_details()
end

local function save_menu_return()
	local s = M.state
	if s.mode ~= "gallery" then
		return
	end
	s.menu_return = {
		title = s.title,
		all_entries = s.all_entries,
		entries = s.entries,
		filter = s.filter,
		selected = s.selected,
		page_start = s.page_start,
		scope_key = s.scope_key,
		scope_opts = s.scope_opts,
		search_opts = s.search_opts,
		search_goal = s.search_goal,
		query = s.query,
		next_cursor = s.next_cursor,
		thumbnails = s.thumbnails,
	}
end

local function restore_menu_return()
	local s = M.state
	local saved = s.menu_return
	if not saved then
		return false
	end
	s.menu_return = nil
	s.mode = "gallery"
	for k, v in pairs(saved) do
		s[k] = v
	end
	s.rendered_sig = nil
	render_gallery()
	render_details()
	return true
end

local function close_preview()
	local s = M.state
	local win, buf = s.preview_win, s.preview_buf
	s.preview_win, s.preview_buf, s.preview_entry = nil, nil, nil
	if buf and vim.api.nvim_buf_is_valid(buf) then
		pcall(function()
			require("snacks").image.placement.clean(buf)
		end)
	end
	if win and vim.api.nvim_win_is_valid(win) then
		vim.api.nvim_win_close(win, true)
	end
	local back = s.preview_return_win
	s.preview_return_win = nil
	if back and vim.api.nvim_win_is_valid(back) then
		vim.api.nvim_set_current_win(back)
	end
	render_gallery()
	render_details()
end

local function place_preview_image(buf, path)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local W, H = vim.o.columns, vim.o.lines
	pcall(function()
		local snacks = require("snacks")
		snacks.image.placement.clean(buf)
		local opts = { width = W - 8, height = H - 8 }
		local size = img_dims(path)
		if size and size.width > 0 and size.height > 0 then
			local w, h = fit_to_cells(size.width, size.height, W - 8, H - 8)
			opts.width = w
			opts.height = h
			opts.info = { size = size, dpi = { width = 96, height = 96 } }
		end
		local lines = {}
		for _ = 1, (opts.height or (H - 8)) do lines[#lines + 1] = "" end
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false
		snacks.image.placement.new(buf, path, opts)
	end)
end

local function is_video(entry)
	local u = entry and entry.url or ""
	return type(u) == "string" and (u:match("%.mp4") or u:match("%.webm") or u:match("%.mov")) or false
end

local function open_preview()
	local s = M.state
	if s.preview_win and vim.api.nvim_win_is_valid(s.preview_win) then
		close_preview()
		return
	end
	if s.mode ~= "gallery" then
		return
	end
	local entry = current_entry()
	if not entry then
		return
	end
	if is_video(entry) then
		vim.fn.jobstart({ "mpv", "--loop-file=inf", "--really-quiet", entry.url }, { detach = true })
		vim.notify("civilex: playing video in mpv", vim.log.levels.INFO)
		return
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	local W, H = vim.o.columns, vim.o.lines
	local win = vim.api.nvim_open_win(buf, false, {
		relative = "editor",
		width = W - 4,
		height = H - 4,
		row = 2,
		col = 2,
		border = "rounded",
		style = "minimal",
		zindex = 100,
		title = " Image · <Tab>/<Esc> back ",
		title_pos = "center",
	})
	vim.wo[win].winhighlight = "NormalFloat:Normal"
	s.preview_win = win
	s.preview_buf = buf
	s.preview_entry = entry
	s.preview_return_win = vim.api.nvim_get_current_win()
	local opts = { buffer = buf, nowait = true }
	vim.keymap.set("n", "<Tab>", close_preview, opts)
	vim.keymap.set("n", "<Esc>", close_preview, opts)
	vim.keymap.set("n", "q", function()
		M.close()
	end, opts)
	vim.api.nvim_set_current_win(win)
	local id = entry.id
	local thumb = cache.thumb_path(id)
	if vim.loop.fs_stat(thumb) then
		place_preview_image(buf, thumb)
	end
	cache.ensure_full(entry, function(path)
		vim.schedule(function()
			if s.active and s.preview_buf == buf and s.preview_entry and s.preview_entry.id == id and path then
				place_preview_image(buf, path)
			end
		end)
	end)
end

M.actions = {
	insert_prompt = function()
		local entry = current_entry()
		if entry then
			insert_text(entry.prompt)
		end
	end,
	insert_negative = function()
		local entry = current_entry()
		if entry then
			if entry.negative == "" then
				vim.notify("civilex: no negative prompt on this image", vim.log.levels.INFO)
			else
				insert_text(entry.negative)
			end
		end
	end,
	copy_prompt = function()
		local entry = current_entry()
		if entry then
			vim.fn.setreg("+", entry.prompt)
			vim.notify("civilex: prompt copied to clipboard")
		end
	end,
	search_similar = function(keep_base)
		local entry = current_entry()
		if not entry then
			return
		end
		local parts = {}
		if type(entry.tags) == "table" and #entry.tags > 0 then
			for i = 1, math.min(4, #entry.tags) do
				parts[#parts + 1] = entry.tags[i]
			end
		else
			for w in (entry.prompt or ""):gmatch("%S+") do
				if #w > 2 then
					parts[#parts + 1] = w
				end
				if #parts >= 5 then
					break
				end
			end
		end
		local q = table.concat(parts, " ")
		if q == "" then
			vim.notify("civilex: no tags/prompt to search", vim.log.levels.WARN)
			return
		end
		local s = M.state
		if not keep_base then
			s.base_model = nil
		end
		s.filter = q
		search_keywords(q)
	end,
	open_post = function()
		local entry = current_entry()
		if entry then
			vim.fn.system({ "xdg-open", M.state.cfg.api_base .. "/posts/" .. tostring(entry.postId or entry.id) })
		end
	end,
	open_image = function()
		local entry = current_entry()
		if entry and entry.url then
			vim.fn.system({ "xdg-open", entry.url })
		end
	end,
	toggle_view = function()
		M.state.thumbnails = not M.state.thumbnails
		render_gallery()
		render_details()
	end,
	start_search = function()
		local s = M.state
		start_input(" ❯ ")
	end,
	submit_input = function()
		local s = M.state
		local query = finish_input()
		if s.mode == "gallery" and query ~= "" and query == s.query and s.search_opts and not s.loading then
			render_gallery()
			render_details()
			return
		end
		s.filter = query
		if s.mode == "models" then
			M.actions.load_models(query)
		elseif s.mode == "tags" or s.mode == "base_models" or s.mode == "cache" then
			M.actions.apply_filter(query)
		elseif
			s.mode == "gallery"
			and s.scope_opts
			and (s.scope_opts.modelVersionId or s.scope_opts.tags)
			and not s.search_opts
		then
			M.actions.apply_filter(query)
		elseif
			s.mode == "gallery"
			and not s.search_opts
			and s.scope_key
			and (
				(s.scope_opts == nil)
				or (not s.scope_opts.modelVersionId and not s.scope_opts.tags and not s.scope_opts.baseModels)
			)
		then
			M.actions.apply_filter(query)
		elseif
			s.mode == "gallery"
			and not s.thumbnails
			and not s.search_opts
			and not (s.base_model and s.base_model ~= "")
		then
			M.actions.apply_filter(query)
		else
			search_keywords(query)
		end
	end,
	cancel_input = function()
		local s = M.state
		vim.cmd("stopinsert")
		s.input = false
		vim.bo[s.gallery_buf].modifiable = false
		vim.bo[s.gallery_buf].modified = false
		render_gallery()
		render_details()
	end,
	apply_filter = function(query)
		local s = M.state
		s.filter = vim.trim(query or "")
		local words = {}
		for word in s.filter:gmatch("%S+") do
			words[#words + 1] = word:lower()
		end
		local source = s.mode == "gallery" and s.all_entries or s.menu_items_all
		local base = s.base_model
		if not words[1] and not (s.mode == "gallery" and base and base ~= "") then
			if s.mode == "gallery" then
				s.entries = s.all_entries
			else
				s.menu_items = s.menu_items_all
			end
		else
			local out = {}
			for _, entry in ipairs(source or {}) do
				local ok = s.mode == "gallery" and prompt_matches(entry, words)
					or ((entry.text or ""):lower():find(words[1], 1, true) ~= nil)
				if ok then
					out[#out + 1] = entry
				end
			end
			if s.mode == "gallery" then
				s.entries = out
			else
				s.menu_items = out
			end
		end
		s.selected = 1
		s.page_start = 1
		render_gallery()
		render_details()
	end,
	load_models = function(query, extra)
		local s = M.state
		if s.mode == "gallery" then
			save_menu_return()
		end
		s.menu_query = query or ""
		local params = { sort = s.model_sort or s.cfg.models.sort }
		for k, v in pairs(extra or {}) do
			params[k] = v
		end
		vim.notify("civilex: searching models on " .. s.cfg.api_base .. "…", vim.log.levels.INFO)
		api.models(s.cfg, query or "", params, function(data)
			if not data then
				return
			end
			local items = {}
			for _, model in ipairs(data.items or {}) do
				for _, version in ipairs(model.modelVersions or {}) do
					items[#items + 1] = {
						text = string.format(
							"%-28s %-18s %-12s ♥%d",
							short(model.name, 28),
							short(version.name or "", 18),
							short(version.baseModel or model.type or "", 12),
							(version.stats or {}).thumbsUpCount or 0
						),
						model = model,
						version = version,
					}
				end
			end
			vim.schedule(function()
				if not s.active then
					return
				end
				s.menu_items_all = items
				set_menu("models", items, "Civitai Models · " .. (s.model_sort or s.cfg.models.sort))
			end)
		end)
	end,
	load_base_models = function()
		local s = M.state
		if s.mode == "gallery" then
			save_menu_return()
		end
		local items = {}
		for _, name in ipairs(s.cfg.base_models or {}) do
			items[#items + 1] = { text = name, base_model = name }
		end
		s.menu_items_all = items
		set_menu("base_models", items, "Base Models")
	end,
	load_cache_scopes = function()
		local s = M.state
		if s.mode == "gallery" then
			save_menu_return()
		end
		local items = cache.list_scopes()
		table.insert(items, 1, { key = "__all__", text = "All cached images", path = nil })
		s.menu_items_all = items
		set_menu("cache", items, "Cached Scopes")
	end,
	cycle_model_sort = function()
		local s = M.state
		if s.mode == "models" then
			local sorts = s.cfg.models.sorts
			local idx = 1
			for i, name in ipairs(sorts) do
				if name == s.model_sort then
					idx = i % #sorts + 1
					break
				end
			end
			s.model_sort = sorts[idx]
			M.actions.load_models(s.menu_query)
			return
		end
		local sorts = s.cfg.fetch.sorts or { s.cfg.fetch.sort }
		local idx = 1
		for i, name in ipairs(sorts) do
			if name == s.cfg.fetch.sort then
				idx = i % #sorts + 1
				break
			end
		end
		s.cfg.fetch.sort = sorts[idx]
		if s.title and s.title:match("^Cache:") then
			local sort = s.cfg.fetch.sort
			local list = s.all_entries or {}
			table.sort(list, function(a, b)
				if sort == "Newest" then
					return (a.createdAt or "") > (b.createdAt or "")
				end
				if sort == "Oldest" then
					return (a.createdAt or "") < (b.createdAt or "")
				end
				if sort == "Most Comments" then
					return ((a.stats and a.stats.commentCount) or 0) > ((b.stats and b.stats.commentCount) or 0)
				end
				return (a.likes or 0) > (b.likes or 0)
			end)
			s.all_entries = list
			M.actions.apply_filter(s.filter)
			vim.notify("civilex: sort " .. sort, vim.log.levels.INFO)
			return
		end
		vim.notify("civilex: sort " .. s.cfg.fetch.sort, vim.log.levels.INFO)
		if s.search_opts then
			M.actions.refresh()
		elseif s.scope_opts and (s.scope_opts.modelVersionId or s.scope_opts.tags or s.scope_opts.baseModels) then
			local key = cache.scope_key(
				s.cfg.site,
				(s.scope_key or "scope") .. "-" .. s.cfg.fetch.sort:lower():gsub("[^%w]+", "-")
			)
			fetch_scope(s.scope_opts, key, s.title)
		else
			M.actions.default_scope()
		end
	end,
	load_tags = function()
		local s = M.state
		if s.mode == "gallery" then
			save_menu_return()
		end
		vim.notify("civilex: loading tags…", vim.log.levels.INFO)
		api.tags(s.cfg, function(data)
			if not data then
				return
			end
			local items = {}
			for _, tag in ipairs(data.items or {}) do
				if tag.name and tag.link then
					items[#items + 1] = { text = tag.name, link = tag.link }
				end
			end
			vim.schedule(function()
				if not s.active then
					return
				end
				s.menu_items_all = items
				set_menu("tags", items, "Civitai Tags")
			end)
		end)
	end,
	confirm_menu = function()
		local s = M.state
		local item = s.menu_items[s.selected]
		if not item then
			return
		end
		if s.mode == "base_models" then
			local base = item.base_model or item.text or ""
			s.last_model = ""
			s.base_model = base
			s.menu_return = nil
			s.filter = ""
			s.query = ""
			fetch_scope(
				{ baseModels = base },
				cache.scope_key(
					s.cfg.site,
					"base-"
						.. base:lower():gsub("[^%w]+", "-")
						.. "-"
						.. (s.cfg.fetch.sort or ""):lower():gsub("[^%w]+", "-")
				),
				"Base: " .. base
			)
		elseif s.mode == "models" then
			local base = item.version and item.version.baseModel or ""
			local id = item.version and item.version.id
			s.last_model = ""
			s.base_model = base
			s.menu_return = nil
			s.filter = ""
			s.query = ""
			if id then
				vim.notify("civilex: loading prompts for " .. (item.model.name or "model"), vim.log.levels.INFO)
				fetch_scope(
					{ modelVersionId = tostring(id) },
					cache.scope_key(s.cfg.site, "version-" .. id),
					item.model.name .. " - " .. (item.version.name or "")
				)
			elseif base ~= "" then
				search_keywords("")
			end
		elseif s.mode == "tags" then
			M.actions.load_models("", { tag = item.text })
		elseif s.mode == "cache" then
			s.menu_return = nil
			s.mode = "gallery"
			s.scope_key = item.key
			s.scope_opts = {}
			s.search_opts = nil
			s.base_model = nil
			s.filter = ""
			s.query = ""
			s.title = item.key == "__all__" and "Cache: all" or ("Cache: " .. item.key)
			s.all_entries = item.key == "__all__" and cache.load_all() or cache.load(item.key)
			s.next_cursor = nil
			M.actions.apply_filter("")
		end
	end,
	load_more = function()
		local s = M.state
		if s.mode ~= "gallery" then
			vim.notify("civilex: no more pages for this scope", vim.log.levels.INFO)
			return
		end
		if s.search_opts then
			if not s.next_cursor and not (s.search_opts and s.search_opts.cursor) then
				vim.notify("civilex: no more pages for this scope", vim.log.levels.INFO)
				return
			end
			s.search_goal = s.search_goal + math.max(s.geometry.visible * 2, s.cfg.fetch.search_target)
			continue_search()
			return
		end
		if not s.next_cursor then
			vim.notify("civilex: no more pages for this scope", vim.log.levels.INFO)
			return
		end
		local token = s.token
		vim.notify("civilex: loading more…", vim.log.levels.INFO)
		api.images_page(s.cfg, {
			modelVersionId = s.scope_opts.modelVersionId,
			baseModels = s.scope_opts.baseModels,
			tags = s.scope_opts.tags,
			cursor = s.next_cursor,
		}, function(data)
			if not data or not s.active or s.token ~= token then
				return
			end
			local entries = {}
			for _, image in ipairs(data.items or {}) do
				local entry = cache.to_entry(image)
				if entry and entry.likes >= s.cfg.fetch.min_likes then
					entries[#entries + 1] = entry
				end
			end
			if s.scope_key then
				cache.append(s.scope_key, entries)
				cache.save_cursor(s.scope_key, (data.metadata or {}).nextCursor)
			end
			s.next_cursor = (data.metadata or {}).nextCursor
			vim.schedule(function()
				if s.active then
					s.all_entries = s.scope_key and cache.load(s.scope_key) or s.all_entries
					update_entries()
				end
			end)
		end)
	end,
	refresh = function()
		local s = M.state
		-- retry thumbs for visible entries
		if s.mode == "gallery" and s.entries then
			local g = s.geometry or {}
			local visible = g.visible or 12
			for i = s.page_start or 1, math.min(#s.entries, (s.page_start or 1) + visible - 1) do
				local e = s.entries[i]
				if e and e.id then
					local base = vim.fn.stdpath("cache") .. "/civilex/thumbs/" .. tostring(e.id)
					for _, p in ipairs(vim.fn.glob(base .. "*", false, true)) do
						vim.loop.fs_unlink(p)
					end
				end
			end
			s.rendered_sig = nil
		end
		if s.title and s.title:match("^Cache:") then
			if s.scope_key == "__all__" then
				s.all_entries = cache.load_all()
			else
				s.all_entries = cache.load(s.scope_key)
			end
			M.actions.apply_filter(s.filter)
			render_gallery()
			return
		end
		if s.search_opts then
			cache.save_cursor(s.search_opts.key, nil)
			search_keywords(s.query)
		elseif s.scope_key and s.scope_opts then
			fetch_scope(s.scope_opts, s.scope_key, s.title)
		else
			M.actions.default_scope()
		end
	end,
	switch_site = function()
		local s = M.state
		config.set_site(s.cfg, config.next_site(s.cfg))
		vim.notify("civilex: active site is now " .. s.cfg.api_base, vim.log.levels.INFO)
		M.session = nil
		s.menu_return = nil
		s.scope_key = nil
		s.scope_opts = {}
		s.search_opts = nil
		s.query = ""
		M.actions.default_scope()
	end,
	default_scope = function()
		local s = M.state
		s.filter = ""
		s.search_opts = nil
		s.query = ""
		M.actions.apply_filter("")
		local sort = s.cfg.fetch.sort or "Most Reactions"
		local period = s.cfg.fetch.period or "Month"
		fetch_scope(
			{},
			cache.scope_key(
				s.cfg.site,
				"top-" .. period:lower():gsub("[^%w]+", "-") .. "-" .. sort:lower():gsub("[^%w]+", "-")
			),
			"Top prompts (" .. period .. ", " .. sort .. ")"
		)
	end,
	back = function()
		local s = M.state
		if s.preview_win then
			close_preview()
		elseif s.mode ~= "gallery" and restore_menu_return() then
			return
		elseif s.mode == "gallery" and s.title and s.title:match("^Cache:") then
			M.actions.default_scope()
		else
			M.close()
		end
	end,
	toggle_preview = function()
		open_preview()
	end,
	close_preview = close_preview,
	reset_session = function()
		M.session = nil
	end,
	close = function()
		M.close()
	end,
}

local function map_keys(buf)
	local is_gallery = (buf == M.state.gallery_buf)
	local map = function(key, action, desc)
		vim.keymap.set("n", key, function()
			local fn = type(action) == "function" and action or M.actions[action]
			fn()
		end, { buffer = buf, desc = desc, nowait = true })
	end
	local gmap = function(key, action, desc)
		if not is_gallery then
			return
		end
		map(key, action, desc)
	end
	local row_step = function()
		return M.state.mode == "gallery"
				and M.state.thumbnails
				and require("snacks").image.supports_terminal()
				and (M.state.geometry.cols or 1)
			or 1
	end
	local page_step = function()
		return M.state.geometry.visible or 1
	end

	gmap("j", function()
		move(row_step())
	end, "Next row")
	gmap("k", function()
		move(-row_step())
	end, "Previous row")
	gmap("l", function()
		move(1)
	end, "Next item")
	gmap("h", function()
		move(-1)
	end, "Previous item")
	gmap("<Down>", function()
		move(row_step())
	end, "Next row")
	gmap("<Up>", function()
		move(-row_step())
	end, "Previous row")
	gmap("<Right>", function()
		move(1)
	end, "Next item")
	gmap("<Left>", function()
		move(-1)
	end, "Previous item")
	gmap("<C-d>", function()
		move(page_step())
	end, "Next page")
	gmap("<C-u>", function()
		move(-page_step())
	end, "Previous page")
	map("<C-j>", function()
		local s = M.state
		pcall(function()
			if s.details_win and vim.api.nvim_win_is_valid(s.details_win) then
				vim.api.nvim_win_call(s.details_win, function()
					local view = vim.fn.winsaveview()
					local maxline = vim.fn.line("$")
					view.lnum = math.min(maxline, view.lnum + 5)
					view.topline = math.min(math.max(1, maxline - vim.api.nvim_win_get_height(0) + 1), view.topline + 5)
					vim.fn.winrestview(view)
				end)
				local pos = vim.api.nvim_win_get_cursor(s.details_win)
				s.details_scroll = math.max(0, pos[1] - 1)
			end
		end)
	end, "Scroll details down")
	map("<C-k>", function()
		local s = M.state
		pcall(function()
			if s.details_win and vim.api.nvim_win_is_valid(s.details_win) then
				vim.api.nvim_win_call(s.details_win, function()
					local view = vim.fn.winsaveview()
					view.lnum = math.max(1, view.lnum - 5)
					view.topline = math.max(1, view.topline - 5)
					vim.fn.winrestview(view)
				end)
				local pos = vim.api.nvim_win_get_cursor(s.details_win)
				s.details_scroll = math.max(0, pos[1] - 1)
			end
		end)
	end, "Scroll details up")
	map("<C-l>", function()
		local s = M.state
		if s.details_win and vim.api.nvim_win_is_valid(s.details_win) then
			vim.api.nvim_set_current_win(s.details_win)
		end
	end, "Focus details")
	map("<C-h>", function()
		local s = M.state
		if s.gallery_win and vim.api.nvim_win_is_valid(s.gallery_win) then
			vim.api.nvim_set_current_win(s.gallery_win)
		end
	end, "Focus gallery")
	map("gx", function()
		local s = M.state
		local line = vim.api.nvim_get_current_line()
		local user = line:match("Author:%s+(.+)")
		if user and s.entries[s.selected] and s.entries[s.selected].username then
			vim.fn.system({ "xdg-open", s.cfg.api_base .. "/user/" .. s.entries[s.selected].username })
			return
		end
		local url = line:match("(https?://%S+)")
		if url then
			vim.fn.system({ "xdg-open", url })
		end
	end, "Open link")
	gmap("<ScrollWheelDown>", function()
		move(row_step())
	end, "Scroll down")
	gmap("<ScrollWheelUp>", function()
		move(-row_step())
	end, "Scroll up")
	-- gg/G used for similar search; use <C-Home>/<C-End> style alternatives not added

	gmap("_", function()
		local s = M.state
		if s.mode ~= "gallery" or not s.thumbnails or not require("snacks").image.supports_terminal() then
			s.selected = s.page_start
			update_selection()
			return
		end
		local g = s.geometry
		local cols = g.cols or 1
		local row = math.floor((s.selected - s.page_start) / cols)
		s.selected = math.min(#s.entries, s.page_start + row * cols)
		update_selection()
	end, "Line start")
	gmap("$", function()
		local s = M.state
		if s.mode ~= "gallery" or not s.thumbnails or not require("snacks").image.supports_terminal() then
			local list = s.mode == "gallery" and s.entries or s.menu_items
			local g = s.geometry
			local visible = g.visible or #list
			s.selected = math.min(#list, s.page_start + visible - 1)
			update_selection()
			return
		end
		local g = s.geometry
		local cols = g.cols or 1
		local row = math.floor((s.selected - s.page_start) / cols)
		s.selected = math.min(#s.entries, s.page_start + row * cols + cols - 1)
		update_selection()
	end, "Line end")
	if is_gallery then
		vim.keymap.set("n", "<LeftMouse>", function()
			local s = M.state
			local m = vim.fn.getmousepos()
			if s.mode ~= "gallery" or not s.thumbnails or not require("snacks").image.supports_terminal() then
				-- list/menu: select by line
				local line = m.line
				local idx
				if s.mode == "gallery" then
					idx = s.page_start + (line - 2)
				else
					idx = s.page_start + (line - 3)
				end
				local list = s.mode == "gallery" and s.entries or s.menu_items
				if idx >= 1 and idx <= #list then
					s.selected = idx
					update_selection()
				end
				return
			end
			local g = s.geometry
			if not g.cols then
				return
			end
			local winrow = m.winrow
			local wincol = m.wincol
			local grid_row = math.floor((winrow - 2) / g.cell_h)
			local grid_col = math.floor((wincol - 2) / (g.thumb_width + g.cell_gap))
			if grid_row < 0 or grid_col < 0 or grid_col >= g.cols or grid_row >= g.rows then
				return
			end
			local idx = s.page_start + grid_row * g.cols + grid_col
			if idx >= 1 and idx <= #s.entries then
				s.selected = idx
				update_selection()
			end
		end, { buffer = buf, nowait = true, desc = "Select image" })
	end
	if is_gallery then
		vim.keymap.set("n", "<2-LeftMouse>", function()
			local s = M.state
			local m = vim.fn.getmousepos()
			if s.mode ~= "gallery" then
				return
			end
			local g = s.geometry
			if s.thumbnails and require("snacks").image.supports_terminal() and g.cols then
				local grid_row = math.floor((m.winrow - 2) / g.cell_h)
				local grid_col = math.floor((m.wincol - 2) / (g.thumb_width + g.cell_gap))
				if grid_row >= 0 and grid_col >= 0 and grid_col < g.cols and grid_row < g.rows then
					local idx = s.page_start + grid_row * g.cols + grid_col
					if idx >= 1 and idx <= #s.entries then
						s.selected = idx
						update_selection()
					end
				end
			end
			open_preview()
		end, { buffer = buf, nowait = true, desc = "Open preview" })
	end
	map("<CR>", function()
		local s = M.state
		if not is_gallery then
			local line = vim.api.nvim_get_current_line()
			local user = line:match("Author:%s+(.+)")
			if user and s.entries[s.selected] and s.entries[s.selected].username then
				vim.fn.system({ "xdg-open", s.cfg.api_base .. "/user/" .. s.entries[s.selected].username })
				return
			end
			local url = line:match("(https?://%S+)")
			if url then
				vim.fn.system({ "xdg-open", url })
				return
			end
		end
		if s.mode == "gallery" then
			M.actions.insert_prompt()
		else
			M.actions.confirm_menu()
		end
	end, "Select")
	map("N", "insert_negative", "Insert negative prompt")
	map("y", "copy_prompt", "Copy prompt")
	gmap("v", function()
		M.actions.search_similar(true)
	end, "Similar (same base)")
	gmap("V", function()
		M.actions.search_similar(false)
	end, "Similar (all models)")
	gmap("G", function()
		local st = M.state
		local list = st.mode == "gallery" and st.entries or st.menu_items
		if #list == 0 then
			return
		end
		st.selected = #list
		update_selection()
	end, "Bottom")
	if is_gallery then
		vim.keymap.set("n", "gg", function()
			local st = M.state
			local list = st.mode == "gallery" and st.entries or st.menu_items
			if #list == 0 then
				return
			end
			st.selected = 1
			update_selection()
		end, { buffer = buf, nowait = true, desc = "Top" })
	end
	map("o", "open_post", "Open civitai post")
	map("O", "open_image", "Open image URL")
	map("x", "toggle_view", "Toggle thumbnails/list")
	map("<Tab>", "toggle_preview", "Fullscreen image")
	map("S", "cycle_model_sort", "Cycle model sort")
	map("s", "cycle_model_sort", "Sort")
	map("/", "start_search", "Search prompts")
	map("a", "start_search", "Edit/search")
	map("A", "start_search", "Edit/search")
	map("m", function()
		M.actions.load_base_models()
	end, "Browse base models")
	map("M", function()
		M.actions.load_models("")
	end, "Browse models")
	map("t", "switch_site", "Switch site (.com/.red)")
	map("c", "load_cache_scopes", "Cached scopes")
	map("T", "load_tags", "Browse tags")
	map("L", "load_more", "Load more")
	map("r", "refresh", "Refresh")
	map("q", "close", "Close")
	map("<Esc>", "back", "Back / close")

	vim.keymap.set("i", "<CR>", M.actions.submit_input, { buffer = buf, desc = "Submit search" })
	vim.keymap.set("i", "<Esc>", M.actions.cancel_input, { buffer = buf, desc = "Cancel search" })
	vim.keymap.set("i", "<C-c>", M.actions.cancel_input, { buffer = buf, desc = "Cancel search" })
end

function M.close()
	local s = M.state
	if not s.active then
		return
	end
	stop_spinner()
	M.session = {
		site = s.cfg and s.cfg.site,
		mode = s.mode,
		title = s.title,
		all_entries = s.all_entries,
		entries = s.entries,
		filter = s.filter,
		selected = s.selected,
		page_start = s.page_start,
		scope_key = s.scope_key,
		scope_opts = s.scope_opts,
		search_opts = s.search_opts,
		search_goal = s.search_goal,
		query = s.query,
		next_cursor = s.next_cursor,
		thumbnails = s.thumbnails,
		menu_items = s.menu_items,
		menu_items_all = s.menu_items_all,
		menu_title = s.menu_title,
		last_model = s.last_model,
		base_model = s.base_model,
	}
	s.token = (s.token or 0) + 1
	s.loading = nil
	s.active = false
	close_preview()
	if s.input then
		vim.cmd("stopinsert")
		s.input = false
	end
	clear_thumbs()
	if s.gallery_buf and vim.api.nvim_buf_is_valid(s.gallery_buf) then
		vim.api.nvim_buf_clear_namespace(s.gallery_buf, hl_ns, 0, -1)
	end
	if s.details_buf and vim.api.nvim_buf_is_valid(s.details_buf) then
		vim.api.nvim_buf_clear_namespace(s.details_buf, hl_ns, 0, -1)
	end
	for _, win in ipairs({ s.gallery_win, s.details_win }) do
		if win and vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
	end
	if s.augroup then
		vim.api.nvim_del_augroup_by_id(s.augroup)
		s.augroup = nil
	end
	s.gallery_win, s.details_win = nil, nil
	s.gallery_buf, s.details_buf = nil, nil
	if s.origin_win and vim.api.nvim_win_is_valid(s.origin_win) then
		vim.api.nvim_set_current_win(s.origin_win)
	end
end

function M.open(cfg, start_mode)
	M.close()

	local s = M.state
	local origin_buf = vim.api.nvim_get_current_buf()
	local origin_win = vim.api.nvim_get_current_win()
	local origin_cursor = vim.api.nvim_win_get_cursor(origin_win)

	local ui = cfg.ui
	local W, H = vim.o.columns, vim.o.lines
	local width = math.max(60, math.floor(W * ui.width))
	local height = math.max(16, math.floor(H * ui.height))
	local right_w = math.min(ui.details_width, math.floor(width * 0.36))
	local left_w = width - right_w - 1
	local row = math.max(0, math.floor((H - height) / 2))
	local col = math.max(0, math.floor((W - width) / 2))

	local gallery_buf = vim.api.nvim_create_buf(false, true)
	local details_buf = vim.api.nvim_create_buf(false, true)
	for _, buf in ipairs({ gallery_buf, details_buf }) do
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "wipe"
		vim.bo[buf].swapfile = false
		vim.bo[buf].modifiable = false
		vim.bo[buf].filetype = "civilex"
	end

	local gallery_win = vim.api.nvim_open_win(gallery_buf, true, {
		relative = "editor",
		width = left_w,
		height = height,
		row = row,
		col = col,
		border = "single",
		zindex = 50,
		title = " Civilex Browser ",
		title_pos = "center",
		style = "minimal",
	})
	local details_win = vim.api.nvim_open_win(details_buf, false, {
		relative = "editor",
		width = right_w,
		height = height,
		row = row,
		col = col + left_w + 1,
		border = "single",
		zindex = 50,
		title = " Prompt Details ",
		title_pos = "center",
		style = "minimal",
	})
	vim.wo[gallery_win].winhighlight = "NormalFloat:Normal,FloatBorder:CivilexGen"
	vim.wo[details_win].winhighlight = "NormalFloat:Normal,FloatBorder:FloatBorder"

	s.active = true
	s.cfg = cfg
	s.token = (s.token or 0) + 1
	s.loading = nil
	s.input = false
	s.model_sort = cfg.models.sort
	s.menu_query = ""
	s.menu_return = nil
	local session = M.session
	if session and session.site == cfg.site then
		s.mode = session.mode
		s.title = session.title
		s.all_entries = session.all_entries
		s.entries = session.entries
		s.filter = session.filter
		s.selected = session.selected
		s.page_start = session.page_start
		s.scope_key = session.scope_key
		s.scope_opts = session.scope_opts
		s.search_opts = session.search_opts
		s.search_goal = session.search_goal
		s.query = session.query
		s.next_cursor = session.next_cursor
		s.thumbnails = session.thumbnails
		s.last_model = session.last_model
		s.base_model = session.base_model
		s.menu_items = session.menu_items
		s.menu_items_all = session.menu_items_all
		s.menu_title = session.menu_title
	else
		s.mode = "gallery"
		s.thumbnails = true
		s.all_entries = cache.load(cache.scope_key(cfg.site, "top-month"))
		s.entries = s.all_entries
		s.menu_items = {}
		s.menu_items_all = {}
		s.menu_title = ""
		s.scope_key = cache.scope_key(cfg.site, "top-month")
		s.scope_opts = {}
		s.search_opts = nil
		s.search_goal = 0
		s.query = ""
		s.next_cursor = cache.load_cursor(s.scope_key)
		s.title = "Top prompts (Month)"
		s.selected = 1
		s.page_start = 1
		s.filter = ""
	end
	s.origin_buf = origin_buf
	s.origin_win = origin_win
	s.origin_cursor = origin_cursor
	s.gallery_buf = gallery_buf
	s.gallery_win = gallery_win
	s.details_buf = details_buf
	s.details_win = details_win
	s.gallery_cfg = vim.api.nvim_win_get_config(gallery_win)
	s.thumb_wins = {}
	s.augroup = vim.api.nvim_create_augroup("civilex_ui", { clear = true })
	vim.api.nvim_create_autocmd("WinEnter", {
		group = s.augroup,
		callback = function()
			local st = M.state
			if not st.active then
				return
			end
			if st.gallery_win and vim.api.nvim_win_is_valid(st.gallery_win) then
				vim.wo[st.gallery_win].winhighlight = "NormalFloat:Normal,FloatBorder:"
					.. ((vim.api.nvim_get_current_win() == st.gallery_win) and "CivilexGen" or "Comment")
			end
			if st.details_win and vim.api.nvim_win_is_valid(st.details_win) then
				vim.wo[st.details_win].winhighlight = "NormalFloat:Normal,FloatBorder:"
					.. ((vim.api.nvim_get_current_win() == st.details_win) and "CivilexGen" or "Comment")
			end
		end,
	})
	local resizing = false
	local layout = nil
	local function layout_windows(left_w, right_w, height, row, col)
		local st = M.state
		local cfg_g = { relative = "editor", width = left_w, height = height, row = row, col = col }
		local cfg_d = { relative = "editor", width = right_w, height = height, row = row, col = col + left_w + 1 }
		if st.gallery_win and vim.api.nvim_win_is_valid(st.gallery_win) then
			pcall(vim.api.nvim_win_set_config, st.gallery_win, cfg_g)
		end
		if st.details_win and vim.api.nvim_win_is_valid(st.details_win) then
			pcall(vim.api.nvim_win_set_config, st.details_win, cfg_d)
		end
		st.gallery_cfg = st.gallery_win and vim.api.nvim_win_is_valid(st.gallery_win) and vim.api.nvim_win_get_config(st.gallery_win)
			or st.gallery_cfg
		layout = { left_w = left_w, right_w = right_w, height = height, row = row, col = col, total = left_w + right_w + 1 }
	end
	do
		local gc = vim.api.nvim_win_get_config(gallery_win)
		local row = (type(gc.row) == "number" and gc.row) or (type(gc.row) == "table" and gc.row[false]) or 0
		local col = (type(gc.col) == "number" and gc.col) or (type(gc.col) == "table" and gc.col[false]) or 0
		layout = { left_w = gc.width, right_w = vim.api.nvim_win_get_width(details_win), height = gc.height, row = row, col = col, total = gc.width + vim.api.nvim_win_get_width(details_win) + 1 }
	end

	vim.api.nvim_create_autocmd("VimResized", {
		group = s.augroup,
		callback = function()
			vim.defer_fn(function()
				local st = M.state
				if not st.active or resizing then
					return
				end
				local ui = st.cfg.ui
				local W, H = vim.o.columns, vim.o.lines
				local width = math.max(60, math.floor(W * ui.width))
				local height = math.max(16, math.floor(H * ui.height))
				local right_w = math.min(ui.details_width, math.floor(width * 0.36))
				local left_w = width - right_w - 1
				local row = math.max(0, math.floor((H - height) / 2))
				local col = math.max(0, math.floor((W - width) / 2))
				resizing = true
				layout_windows(left_w, right_w, height, row, col)
				resizing = false
				render_gallery()
				render_details()
			end, 60)
		end,
	})

	vim.api.nvim_create_autocmd("WinResized", {
		group = s.augroup,
		callback = function()
			local st = M.state
			if not st.active or resizing then
				return
			end
			local wins = vim.v.event and vim.v.event.windows or {}
			local touched_g, touched_d = false, false
			for _, w in ipairs(wins) do
				if w == st.gallery_win then touched_g = true end
				if w == st.details_win then touched_d = true end
			end
			if not (touched_g or touched_d) then
				return
			end
			if not (st.gallery_win and vim.api.nvim_win_is_valid(st.gallery_win) and st.details_win and vim.api.nvim_win_is_valid(st.details_win)) then
				return
			end
			local gc = vim.api.nvim_win_get_config(st.gallery_win)
			local dc = vim.api.nvim_win_get_config(st.details_win)
			local row = (type(gc.row) == "number" and gc.row) or (type(gc.row) == "table" and gc.row[false]) or 0
			local col = (type(gc.col) == "number" and gc.col) or (type(gc.col) == "table" and gc.col[false]) or 0
			local height = gc.height or 20
			local total = (layout and layout.total) or ((gc.width or 0) + (dc.width or 0) + 1)
			if total < 40 then
				return
			end
			local left_w, right_w = gc.width, dc.width
			if touched_d and not touched_g then
				right_w = dc.width
				left_w = total - right_w - 1
			else
				left_w = gc.width
				right_w = total - left_w - 1
			end
			if left_w < 20 or right_w < 20 then
				return
			end
			resizing = true
			layout_windows(left_w, right_w, height, row, col)
			resizing = false
			render_gallery()
			render_details()
		end,
	})

	map_keys(gallery_buf)
	map_keys(details_buf)
	start_spinner()

	vim.api.nvim_create_autocmd("WinClosed", {
		group = s.augroup,
		callback = function(e)
			if tonumber(e.match) == gallery_win or tonumber(e.match) == details_win then
				vim.schedule(M.close)
			end
		end,
	})
	vim.api.nvim_create_autocmd("InsertLeave", {
		group = s.augroup,
		callback = function()
			if s.active and s.input then
				M.actions.submit_input()
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "TextChangedI", "CursorMovedI" }, {
		group = s.augroup,
		callback = guard_input,
	})

	render_gallery()
	render_details()

	if start_mode == "gallery" then
		s.mode = "gallery"
		s.menu_return = nil
		if not s.entries[1] then
			M.actions.default_scope()
		else
			render_gallery()
			render_details()
		end
	elseif start_mode == "models" then
		M.actions.load_models("")
	elseif start_mode == "tags" then
		M.actions.load_tags()
	else
		if not (session and session.site == cfg.site) then
			M.actions.refresh()
		end
		if start_mode == "search" then
			M.actions.start_search()
		end
	end
end

return M

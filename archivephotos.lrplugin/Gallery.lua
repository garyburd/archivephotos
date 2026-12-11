--[==[--------------------------------------------------------------------------
Gallery.lua — HTML galleries. No Lightroom imports.
Tests: tests/gallery_test.lua. Lua 5.1-compatible.

index.html lists collections and source folders. Collection pages use
Lightroom's local IDs; folder pages use hashes of their source paths:

	galleries/1234.html
	galleries/folder-1a2b3c4d.html

IDs allow arbitrary collection names and survive renames and moves within
a catalog. Recreating collections in another catalog changes their IDs.
Folder trees come from sourcePath (Manifest.lua), without catalog access.
Only folders containing photos directly get pages; renaming a folder
changes its page path.

Pages show captioned thumbnails linked to photos, ordered by capture time,
then path. Missing thumbnails become text links. Relative links let the
archive move or open from disk. Each publish rebuilds the pages; the
provider removes obsolete .html files from the owned galleries/ directory.
----------------------------------------------------------------------------]==]

local M = {}

M.DIR = 'galleries'
M.INDEX = 'index.html'

---Read JPEG dimensions from the first frame header; return nil if absent
---or truncated, or if data is not JPEG.
---@param data any
---@return integer? width
---@return integer? height
function M.jpegSize(data)
	if type(data) ~= 'string' or data:sub(1, 2) ~= '\255\216' then return nil end
	local i = 3
	while i + 3 <= #data do
		if data:byte(i) ~= 0xFF then return nil end
		local marker = data:byte(i + 1)
		if marker == 0xFF then
			i = i + 1 -- fill byte
		elseif marker == 0x01 or (marker >= 0xD0 and marker <= 0xD8) then
			i = i + 2 -- no length
		elseif marker == 0xD9 or marker == 0xDA then
			return nil -- image data before any frame header
		else
			-- Start-of-frame markers are C0 to CF, except DHT (C4), JPG (C8),
			-- and DAC (CC): length (2), precision (1), height (2), width (2).
			if marker >= 0xC0 and marker <= 0xCF
				and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
				if i + 8 > #data then return nil end
				local h = data:byte(i + 5) * 256 + data:byte(i + 6)
				local w = data:byte(i + 7) * 256 + data:byte(i + 8)
				return w, h
			end
			i = i + 2 + data:byte(i + 2) * 256 + data:byte(i + 3)
		end
	end
	return nil
end

local HTML_ESCAPES = { ['&'] = '&amp;', ['<'] = '&lt;', ['>'] = '&gt;', ['"'] = '&quot;', ["'"] = '&#39;' }

---Escape s for HTML text and attribute values.
---@param s string
---@return string
function M.escape(s)
	return (tostring(s):gsub('[&<>"\']', HTML_ESCAPES))
end

---Percent-encode a relative path for use as a URL, keeping slashes.
---@param path string
---@return string
function M.url(path)
	return (path:gsub('[^%w%-%._~/]', function(c)
		return string.format('%%%02X', c:byte())
	end))
end

---@class GalleryNode
---@field name string
---@field id (integer|string)? names the node's page; nil for a node without one
---@field photos string[]? photo paths
---@field collections GalleryNode[]? children

---@class GalleryPage
---@field path string relative to the directory, with forward slashes
---@field name string the collection's or folder's name
---@field trail string[] names of the enclosing sets or folders, outermost first
---@field photos string[] photo paths

local function byName(a, b) return a.name < b.name end

local function sortedCopy(list, less)
	local out = {}
	for i, v in ipairs(list or {}) do out[i] = v end
	table.sort(out, less)
	return out
end

---Plan pages in tree order, siblings sorted by name. Nodes with id get a
---page; collections holds children. Return pages and their node mapping;
---pass existing results to append.
---@param nodes GalleryNode[]
---@param pages GalleryPage[]?
---@param pageOf table<table, GalleryPage>?
---@return GalleryPage[] pages
---@return table<table, GalleryPage> pageOf
function M.plan(nodes, pages, pageOf)
	pages, pageOf = pages or {}, pageOf or {}
	local function walk(level, trail)
		for _, node in ipairs(sortedCopy(level, byName)) do
			if node.id then
				local page = {
					path = M.DIR .. '/' .. tostring(node.id) .. '.html',
					name = node.name,
					trail = trail,
					photos = node.photos or {},
				}
				pages[#pages + 1] = page
				pageOf[node] = page
			end
			if node.collections then
				local inner = {}
				for i, t in ipairs(trail) do inner[i] = t end
				inner[#inner + 1] = node.name
				walk(node.collections, inner)
			end
		end
	end
	walk(nodes, {})
	return pages, pageOf
end

M.NO_FOLDER = '(no folder)'

-- djb2, as 8 hex digits: stable across publishes and Lua versions.
local function hash(s)
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
	return string.format('%08x', h)
end

---Build a source folder tree for plan. Direct photos give a node photos
---and id; subfolders give it collections. Group folderless paths in NO_FOLDER.
---@param photos ManifestPhoto[]
---@return GalleryNode[]
function M.folders(photos)
	local top, children, pathOf = {}, {}, {}
	local function child(list, parent, name, path)
		local key = children[parent]
		if not key then key = {}; children[parent] = key end
		local node = key[name]
		if not node then
			node = { name = name }
			key[name] = node
			pathOf[node] = path
			list[#list + 1] = node
		end
		return node
	end
	for _, p in ipairs(photos) do
		local dir = type(p.sourcePath) == 'string' and p.sourcePath:match('^(.*)/[^/]*$')
		local node
		if dir and dir ~= '' then
			local list, parent, path = top, top, ''
			for name in dir:gmatch('[^/]+') do
				path = path .. '/' .. name
				node = child(list, parent, name, path)
				node.collections = node.collections or {}
				list, parent = node.collections, node
			end
		else
			node = child(top, top, M.NO_FOLDER, '')
		end
		node.photos = node.photos or {}
		node.photos[#node.photos + 1] = p.path
	end

	-- Assign IDs in tree order for stable collision handling; omit empty lists.
	local used = {}
	local function finish(level)
		for _, node in ipairs(sortedCopy(level, byName)) do
			if node.photos then
				local id, n = 'folder-' .. hash(pathOf[node]), 1
				while used[id] do
					n = n + 1
					id = 'folder-' .. hash(pathOf[node]) .. '-' .. n
				end
				used[id] = true
				node.id = id
			end
			if node.collections and #node.collections == 0 then node.collections = nil end
			if node.collections then finish(node.collections) end
		end
	end
	finish(top)
	return top
end

local STYLE = [[
:root { color-scheme: light dark; --bg: #fff; --fg: #222; --muted: #6b6b6b; --cell: #f0f0f0; }
@media (prefers-color-scheme: dark) {
  :root { --bg: #161616; --fg: #ddd; --muted: #9a9a9a; --cell: #242424; }
}
body { margin: 0 auto; max-width: 1400px; padding: 16px; background: var(--bg); color: var(--fg);
  font: 15px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
a { color: inherit; }
nav { color: var(--muted); font-size: 14px; }
h1 { font-size: 24px; font-weight: 600; margin: 8px 0 16px; }
h2 { font-size: 18px; font-weight: 600; margin: 24px 0 8px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(200px, 1fr)); gap: 12px; }
figure { margin: 0; }
figure > a { display: block; aspect-ratio: 1; background: var(--cell); }
figure img { display: block; width: 100%; height: 100%; object-fit: contain; }
figure > a.missing { display: flex; align-items: center; justify-content: center;
  color: var(--muted); font-size: 13px; }
figcaption { margin-top: 4px; font-size: 14px; overflow-wrap: anywhere; }
ul { padding-left: 20px; }
li { margin: 2px 0; }
.count { color: var(--muted); }
]]

local function head(title)
	return '<!doctype html>\n<html lang="en">\n<meta charset="utf-8">\n'
		.. '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
		.. '<title>' .. M.escape(title) .. '</title>\n'
		.. '<style>\n' .. STYLE .. '</style>\n'
end

-- Pages sit directly in M.DIR, one level below the archive root.
local UP = '../'

---@class GalleryPhoto
---@field caption string?
---@field captureTime string?
---@field thumb string? thumbnail path, when the thumbnail exists

---Render a collection's or folder's page.
---@param page GalleryPage
---@param info table<string, GalleryPhoto> by photo path
---@return string
function M.renderGallery(page, info)
	local photos = sortedCopy(page.photos, function(a, b)
		local ta, tb = (info[a] or {}).captureTime or '', (info[b] or {}).captureTime or ''
		if ta ~= tb then
			if ta == '' or tb == '' then return tb == '' end
			return ta < tb
		end
		return a < b
	end)

	local out = { head(page.name), '<nav><a href="', UP, M.INDEX, '">Index</a>' }
	for _, name in ipairs(page.trail) do
		out[#out + 1] = ' › ' .. M.escape(name)
	end
	out[#out + 1] = '</nav>\n<h1>' .. M.escape(page.name) .. '</h1>\n<main class="grid">\n'
	for _, path in ipairs(photos) do
		local p = info[path] or {}
		local caption = type(p.caption) == 'string' and p.caption ~= '' and p.caption or nil
		local href = UP .. M.url(path)
		out[#out + 1] = '<figure>'
		if p.thumb then
			out[#out + 1] = string.format('<a href="%s"><img src="%s" alt="%s" loading="lazy"></a>',
				href, UP .. M.url(p.thumb), M.escape(caption or path))
		else
			out[#out + 1] = string.format('<a class="missing" href="%s">No thumbnail</a>', href)
		end
		if caption then
			out[#out + 1] = '<figcaption>' .. M.escape(caption):gsub('\r?\n', '<br>') .. '</figcaption>'
		end
		out[#out + 1] = '</figure>\n'
	end
	out[#out + 1] = '</main>\n'
	return table.concat(out)
end

---Render collection and folder trees, linking nodes to their pages.
---@param collections GalleryNode[]
---@param folders GalleryNode[] from folders
---@param pageOf table<table, GalleryPage> from plan
---@return string
function M.renderIndex(collections, folders, pageOf)
	local out = { head('Photos'), '<h1>Photos</h1>\n' }
	local function list(nodes)
		out[#out + 1] = '<ul>\n'
		for _, node in ipairs(sortedCopy(nodes, byName)) do
			local page = pageOf[node]
			if page then
				out[#out + 1] = string.format('<li><a href="%s">%s</a> <span class="count">%d</span>',
					M.url(page.path), M.escape(node.name), #page.photos)
			else
				out[#out + 1] = '<li>' .. M.escape(node.name)
			end
			if node.collections then
				out[#out + 1] = '\n'
				list(node.collections)
			end
			out[#out + 1] = '</li>\n'
		end
		out[#out + 1] = '</ul>\n'
	end
	out[#out + 1] = '<h2>Collections</h2>\n'
	list(collections)
	if #folders > 0 then
		out[#out + 1] = '<h2>Folders</h2>\n'
		list(folders)
	end
	return table.concat(out)
end

return M

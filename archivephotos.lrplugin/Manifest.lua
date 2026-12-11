--[==[--------------------------------------------------------------------------
Manifest.lua — manifest specification and encoder. No Lightroom imports.
Tests: tests/manifest_test.lua. Lua 5.1-compatible.

manifest.json indexes a photo directory, independent of Lightroom. Treat
it as permanent data: add fields rather than change them; bump version
only when old readers would misinterpret a change.

Image files hold full metadata. The manifest stores source paths and
collections, plus capture times and captions for use without decoding
images. Add fields only for these purposes.

	{
	  "version": 1,
	  "photos": [
	    {
	      "path": "3c/3cf3e45a531d4e4e961e1ddb2f039cd2.tif",
	      "sourcePath": "Photos/2024/2024-06-14 Tamalpais/DSC04211.ARW",
	      "captureTime": "2024-06-14T18:03:22-07:00",
	      "caption": "Fog over the ridge."
	    }
	  ],
	  "collections": [
	    {
	      "name": "Trips",
	      "collections": [
	        {
	          "name": "2024 Tamalpais",
	          "photos": [
	            "3c/3cf3e45a531d4e4e961e1ddb2f039cd2.tif"
	          ]
	        }
	      ]
	    }
	  ],
	  "unreferenced": [
	    "61/61147f3b882b4ef29f19e72752a648e2.jpg"
	  ]
	}

- path uniquely identifies an existing photo file relative to the manifest
  directory, using forward slashes. Collections reference this path.
  Unlisted files are outside the index.
- sourcePath locates the original file, such as a camera raw file, using
  forward slashes. It starts with the writer's top-level folder name
  (Lightroom's Folders panel), omitting volume and home directories. Files
  outside those folders use only the file name.
- captureTime is ISO 8601, with a UTC offset when the time zone is known.
- caption is the photo's description.
- All photo fields except path are omitted when empty or unknown.
- collections is a tree of groups with a name, optional photos, and child
  collections. Empty lists are omitted. Photos may belong to any number
  of collections, including none.
- unreferenced lists files no longer indexed but still on disk, sorted by
  path. Omit when empty. Readers must not treat these as indexed photos.
- Readers ignore unknown fields.

Sort photos and collection photo lists by path, collections by name, for
deterministic output and readable diffs. Order has no semantic meaning.
----------------------------------------------------------------------------]==]

local M = {}

M.FILE_NAME = 'manifest.json'

-- Write README beside the manifest for readers without Lightroom or this plugin.
M.README_NAME = 'README.txt'
M.README = [[
This archive holds photos with edits applied. Files are named

    {first two characters of its ID}/{ID}.{extension}

ID is a permanent 32-digit hexadecimal identifier. The extension indicates
the format (tif, jxl, jpg, ...). Each photo has a JPEG preview beside it:
{ID}.thumb.jpg. EXIF and XMP metadata include capture time, caption,
keywords, creator, and copyright; read them with photo software or exiftool.

Open index.html in a browser to browse collections and source folders.
Pages in galleries/ link thumbnails to full photos.

manifest.json indexes the archive:

- "version": 1.
- "photos": entries identified by "path", relative to this directory.
  Optional fields: "sourcePath" (the original file's location, starting at
  its top-level folder), "captureTime" (ISO 8601), and "caption". Empty
  fields are omitted; other metadata stays in the images.
- "collections": groups with a "name", optional "photos" (paths), and child
  "collections".
- "unreferenced": files no longer indexed but still on disk. These are
  not indexed photos. Omitted when empty.

Publishing updates this file, the manifest, and the galleries.
]]

local ESCAPES = {
	['\\'] = '\\\\', ['"'] = '\\"',
	['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

---Quote JSON text, escaping backslashes, quotes, and controls. Preserve UTF-8.
---@param s string
---@return string
local function quote(s)
	return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
		return ESCAPES[c] or string.format('\\u%04x', c:byte())
	end) .. '"'
end

---Join rendered JSON items, one per line at depth+1.
---@param open string
---@param items string[]
---@param close string
---@param depth integer
---@return string
local function block(open, items, close, depth)
	if #items == 0 then return open .. close end
	local inner = string.rep('  ', depth + 1)
	return open .. '\n' .. inner .. table.concat(items, ',\n' .. inner)
		.. '\n' .. string.rep('  ', depth) .. close
end

local function nonEmpty(s)
	return type(s) == 'string' and s ~= ''
end

---@class ManifestPhoto
---@field path string
---@field sourcePath string?
---@field captureTime string?
---@field caption string?

---@class ManifestCollection
---@field name string
---@field photos string[]?
---@field collections ManifestCollection[]?

---@param p ManifestPhoto
---@param depth integer
---@return string
local function encodePhoto(p, depth)
	local fields = { '"path": ' .. quote(p.path) }
	if nonEmpty(p.sourcePath) then
		fields[#fields + 1] = '"sourcePath": ' .. quote(p.sourcePath)
	end
	if nonEmpty(p.captureTime) then
		fields[#fields + 1] = '"captureTime": ' .. quote(p.captureTime)
	end
	if nonEmpty(p.caption) then
		fields[#fields + 1] = '"caption": ' .. quote(p.caption)
	end
	return block('{', fields, '}', depth)
end

local function byName(a, b) return a.name < b.name end
local function byPath(a, b) return a.path < b.path end

---Return a sorted copy of list, which may be nil.
local function sorted(list, less)
	local out = {}
	for i, v in ipairs(list or {}) do out[i] = v end
	table.sort(out, less)
	return out
end

---@param c ManifestCollection
---@param depth integer
---@return string
local function encodeCollection(c, depth)
	local fields = { '"name": ' .. quote(c.name) }
	local photos = sorted(c.photos)
	if #photos > 0 then
		for i, path in ipairs(photos) do photos[i] = quote(path) end
		fields[#fields + 1] = '"photos": ' .. block('[', photos, ']', depth + 1)
	end
	local children = sorted(c.collections, byName)
	if #children > 0 then
		for i, child in ipairs(children) do children[i] = encodeCollection(child, depth + 2) end
		fields[#fields + 1] = '"collections": ' .. block('[', children, ']', depth + 1)
	end
	return block('{', fields, '}', depth)
end

---Shorten an absolute path to start at its longest matching root's name.
---Accept macOS or Windows paths and use forward slashes; return just the
---file name if no root matches. Volume roots (/ or C:\) have no name and
---never match.
---@param path string
---@param roots string[] absolute top-level folder paths
---@return string
function M.sourcePath(path, roots)
	path = path:gsub('\\', '/')
	local best
	for _, root in ipairs(roots) do
		root = root:gsub('\\', '/'):gsub('/+$', '')
		if root:find('/', 1, true) and path:sub(1, #root + 1) == root .. '/'
			and (not best or #root > #best) then
			best = root
		end
	end
	if not best then
		return (path:match('[^/]+$')) or path
	end
	local parent = best:match('^(.*)/[^/]+$') or ''
	return path:sub(#parent + 2)
end

---Encode JSON with a trailing newline, without modifying inputs.
---@param photos ManifestPhoto[]
---@param collections ManifestCollection[]
---@param unreferenced string[]? paths
---@return string
function M.encode(photos, collections, unreferenced)
	local items = sorted(photos, byPath)
	for i, p in ipairs(items) do items[i] = encodePhoto(p, 2) end

	local nodes = sorted(collections, byName)
	for i, c in ipairs(nodes) do nodes[i] = encodeCollection(c, 2) end

	local fields = {
		'"version": 1',
		'"photos": ' .. block('[', items, ']', 1),
		'"collections": ' .. block('[', nodes, ']', 1),
	}
	local extra = sorted(unreferenced)
	if #extra > 0 then
		for i, path in ipairs(extra) do extra[i] = quote(path) end
		fields[#fields + 1] = '"unreferenced": ' .. block('[', extra, ']', 1)
	end
	return block('{', fields, '}', 0) .. '\n'
end

return M

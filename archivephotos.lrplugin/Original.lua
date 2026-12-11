--[==[--------------------------------------------------------------------------
Original.lua — published file names. No Lightroom imports.
Tests: tests/original_test.lua. Lua 5.1-compatible.

Photos use {uuid[1:2]}/{uuid}.{ext} under the destination. The UUID is
permanent; archive readers rely on stable names.
----------------------------------------------------------------------------]==]

local M = {}

---Normalize a Lightroom photo UUID: lowercase, dashes removed. Returns nil
---unless the result is 32 hex digits.
---@param uuid any
---@return string?
function M.normalizeUuid(uuid)
	if type(uuid) ~= 'string' then return nil end
	uuid = uuid:lower():gsub('-', '')
	if not uuid:match('^' .. string.rep('%x', 32) .. '$') then return nil end
	return uuid
end

---Return {uuid[1:2]}/{uuid}.{ext}, relative to the destination, with a
---normalized UUID and lowercase rendered extension. On error, return nil
---and a message.
---@param uuid any            the photo's UUID as Lightroom reports it
---@param renderedPath string the rendered file
---@return string? path
---@return string? err
function M.path(uuid, renderedPath)
	local stem = M.normalizeUuid(uuid)
	if not stem then
		return nil, 'bad photo UUID ' .. tostring(uuid)
	end
	local ext = renderedPath:match('%.(%w+)$')
	if not ext then
		return nil, 'rendered file has no extension: ' .. renderedPath
	end
	return stem:sub(1, 2) .. '/' .. stem .. '.' .. ext:lower()
end

---Return the normalized UUID in rel when rel is {shard}/{uuid}{suffix},
---where suffix is a Lua pattern, or nil.
---@param rel string
---@param suffix string
---@return string? uuid
local function uuidOf(rel, suffix)
	local shard, stem = rel:match('^(%x%x)/(%x+)' .. suffix .. '$')
	if stem and #stem == 32 and stem == stem:lower() and shard == stem:sub(1, 2) then
		return stem
	end
	return nil
end

---Check a relative path against the published naming scheme. Cleanup uses
---this to protect unrelated files; thumbnails have a separate check.
---@param rel string
---@return boolean
function M.isPublished(rel)
	return uuidOf(rel, '%.%w+') ~= nil
end

---Return the thumbnail path for a published photo.
---@param path string
---@return string
function M.thumbPath(path)
	return (path:gsub('%.%w+$', '')) .. '.thumb.jpg'
end

---Return a thumbnail path's normalized UUID, or nil.
---@param rel string
---@return string? uuid
function M.thumbUuid(rel)
	return uuidOf(rel, '%.thumb%.jpg')
end

---Return sorted published files absent from listed, plus thumbnails whose
---UUIDs are absent. Protect every UUID in unpublished.
---@param files table<string, any> keyed by path relative to the destination directory
---@param listed table<string, any> keyed by published path
---@param unpublished table<string, boolean> keyed by normalized UUID
---@return string[]
function M.unreferenced(files, listed, unpublished)
	local listedUuids = {}
	for path in pairs(listed) do
		local uuid = uuidOf(path, '%.%w+')
		if uuid then listedUuids[uuid] = true end
	end
	local found = {}
	for rel in pairs(files) do
		local uuid = uuidOf(rel, '%.%w+')
		if uuid then
			if not listed[rel] and not unpublished[uuid] then found[#found + 1] = rel end
		else
			uuid = M.thumbUuid(rel)
			if uuid and not listedUuids[uuid] and not unpublished[uuid] then
				found[#found + 1] = rel
			end
		end
	end
	table.sort(found)
	return found
end

return M

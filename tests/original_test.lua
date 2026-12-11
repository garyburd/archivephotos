-- Unit tests for Original.lua (run with lua). Pure Lua, no Lightroom.
-- usage: lua tests/original_test.lua [path/to/Original.lua]

local M = dofile(arg and arg[1] or 'archivephotos.lrplugin/Original.lua')

local T = dofile('tests/harness.lua')
local eq = T.eq

local UUID = '0f4d2a1e8a7b4d729e3a123456789abc'

--== normalizeUuid ==--
do
	eq(M.normalizeUuid('0F4D2A1E-8A7B-4D72-9E3A-123456789ABC'), UUID, 'lowercased, dashes removed')
	eq(M.normalizeUuid(UUID), UUID, 'already normalized unchanged')
	eq(M.normalizeUuid('0F4D2A1E'), nil, 'too short')
	eq(M.normalizeUuid(UUID .. '0'), nil, 'too long')
	eq(M.normalizeUuid('zz4d2a1e8a7b4d729e3a123456789abc'), nil, 'not hex')
	eq(M.normalizeUuid(nil), nil, 'nil')
end

--== path ==--
do
	local DASHED = '0F4D2A1E-8A7B-4D72-9E3A-123456789ABC'
	eq(M.path(DASHED, '/tmp/x/IMG_0001.avif'), '0f/' .. UUID .. '.avif', 'sharded, extension kept')
	eq(M.path(DASHED, '/tmp/x/IMG_0001.JPG'), '0f/' .. UUID .. '.jpg', 'extension lowercased')
	eq(M.path(DASHED, '/tmp/x.d/IMG.0001.tif'), '0f/' .. UUID .. '.tif', 'last extension only')
	local p, err = M.path(DASHED, '/tmp/x/IMG_0001')
	eq(p, nil, 'no extension')
	eq(err ~= nil, true, 'no extension has a message')
	p, err = M.path('bad', '/tmp/x/IMG_0001.jpg')
	eq(p, nil, 'bad uuid')
	eq(err ~= nil, true, 'bad uuid has a message')
end

--== isPublished ==--
do
	eq(M.isPublished('0f/' .. UUID .. '.avif'), true, 'published path')
	eq(M.isPublished(M.path(UUID, 'x.JPG')), true, 'path round-trips')
	eq(M.isPublished('manifest.json'), false, 'manifest')
	eq(M.isPublished('1f/' .. UUID .. '.avif'), false, 'wrong shard')
	eq(M.isPublished('0F/' .. UUID:upper() .. '.avif'), false, 'uppercase')
	eq(M.isPublished('0f/' .. UUID .. '0.avif'), false, 'long stem')
	eq(M.isPublished('0f/' .. UUID), false, 'no extension')
	eq(M.isPublished('0f/.' .. UUID .. '.avif.archivephotos'), false, 'temporary file')
	eq(M.isPublished('x/0f/' .. UUID .. '.avif'), false, 'nested')
	eq(M.isPublished('0f/notes.txt'), false, 'other file')
	eq(M.isPublished('0f/' .. UUID .. '.thumb.jpg'), false, 'thumbnail')
end

--== thumbPath, thumbUuid ==--
do
	eq(M.thumbPath('0f/' .. UUID .. '.tif'), '0f/' .. UUID .. '.thumb.jpg', 'tif')
	eq(M.thumbPath('0f/' .. UUID .. '.jpg'), '0f/' .. UUID .. '.thumb.jpg', 'jpg')
	eq(M.thumbUuid(M.thumbPath('0f/' .. UUID .. '.jxl')), UUID, 'round-trips')
	eq(M.thumbUuid('0f/' .. UUID .. '.jpg'), nil, 'photo')
	eq(M.thumbUuid('1f/' .. UUID .. '.thumb.jpg'), nil, 'wrong shard')
	eq(M.thumbUuid('0F/' .. UUID:upper() .. '.thumb.jpg'), nil, 'uppercase')
	eq(M.thumbUuid('0f/.' .. UUID .. '.thumb.jpg.archivephotos'), nil, 'temporary file')
end

--== unreferenced ==--
do
	local A, B, C = UUID, '1' .. UUID:sub(2), '2' .. UUID:sub(2)
	local function p(u, ext) return u:sub(1, 2) .. '/' .. u .. '.' .. ext end
	local files = {
		[p(A, 'jxl')] = true, [p(A, 'tif')] = true, [p(A, 'thumb.jpg')] = true,
		[p(B, 'tif')] = true, [p(B, 'thumb.jpg')] = true,
		[p(C, 'tif')] = true, [p(C, 'thumb.jpg')] = true,
		['manifest.json'] = true, ['galleries/7.html'] = true, ['0f/notes.txt'] = true,
	}
	local got = M.unreferenced(files, { [p(A, 'jxl')] = true }, { [C] = true })
	eq(table.concat(got, ' '), table.concat({ p(A, 'tif'), p(B, 'thumb.jpg'), p(B, 'tif') }, ' '),
		'old sibling and unlisted photo with its thumbnail, sorted; unpublished and other files kept')
	eq(#M.unreferenced({}, {}, {}), 0, 'empty')
end

T.finish()

-- Unit tests for Manifest.lua (run with lua). Pure Lua, no Lightroom.
-- usage: lua tests/manifest_test.lua [path/to/Manifest.lua]

local M = dofile(arg and arg[1] or 'archivephotos.lrplugin/Manifest.lua')

local T = dofile('tests/harness.lua')
local eq = T.eq

--== empty ==--
do
	eq(M.encode({}, {}), '{\n  "version": 1,\n  "photos": [],\n  "collections": []\n}\n', 'empty manifest')
end

--== full, exact bytes ==--
do
	local photos = {
		{ path = 'b/b.jpg' },
		{
			path = 'a/a.avif',
			sourcePath = 'Photos/2024/DSC04211.ARW',
			captureTime = '2024-06-14T18:03:22-07:00',
			caption = 'Fog "over"\nthe ridge.',
			title = 'Not a manifest field',
		},
	}
	local collections = {
		{ name = 'Trips', collections = {
			{ name = 'Tam', photos = { 'b/b.jpg', 'a/a.avif' } },
			{ name = 'Empty' },
		} },
		{ name = 'Photos', photos = { 'b/b.jpg' } },
	}
	local want = [[
{
  "version": 1,
  "photos": [
    {
      "path": "a/a.avif",
      "sourcePath": "Photos/2024/DSC04211.ARW",
      "captureTime": "2024-06-14T18:03:22-07:00",
      "caption": "Fog \"over\"\nthe ridge."
    },
    {
      "path": "b/b.jpg"
    }
  ],
  "collections": [
    {
      "name": "Photos",
      "photos": [
        "b/b.jpg"
      ]
    },
    {
      "name": "Trips",
      "collections": [
        {
          "name": "Empty"
        },
        {
          "name": "Tam",
          "photos": [
            "a/a.avif",
            "b/b.jpg"
          ]
        }
      ]
    }
  ]
}
]]
	eq(M.encode(photos, collections), want, 'full manifest')
	eq(photos[1].path, 'b/b.jpg', 'photos not reordered')
	eq(collections[1].collections[1].photos[1], 'b/b.jpg', 'collection photos not reordered')
end

--== omitted and escaped fields ==--
do
	local out = M.encode({ { path = 'x.jpg', caption = 'tab\there \1' } }, {})
	eq(out:find('"caption": "tab\\there \\u0001"', 1, true) ~= nil, true, 'control characters escaped')
	out = M.encode({ { path = 'x.jpg', sourcePath = '', captureTime = '', caption = '' } }, {})
	eq(out, M.encode({ { path = 'x.jpg' } }, {}), 'empty fields omitted')
end

--== unreferenced ==--
do
	eq(M.encode({}, {}, {}), M.encode({}, {}), 'empty unreferenced omitted')
	local list = { 'b/b.jpg', 'a/a.avif' }
	eq(M.encode({}, {}, list),
		'{\n  "version": 1,\n  "photos": [],\n  "collections": [],\n'
		.. '  "unreferenced": [\n    "a/a.avif",\n    "b/b.jpg"\n  ]\n}\n',
		'unreferenced sorted, last')
	eq(list[1], 'b/b.jpg', 'unreferenced not reordered')
end

--== sourcePath ==--
do
	local roots = { '/Volumes/G/Photos', '/Users/me/Pictures/', '/Volumes/G/Photos/2024' }
	eq(M.sourcePath('/Volumes/G/Photos/2023/Tam/DSC1.ARW', roots), 'Photos/2023/Tam/DSC1.ARW', 'starts at root name')
	eq(M.sourcePath('/Users/me/Pictures/a.jpg', roots), 'Pictures/a.jpg', 'trailing slash on root')
	eq(M.sourcePath('/Volumes/G/Photos/2024/x/DSC2.ARW', roots), '2024/x/DSC2.ARW', 'longest root wins')
	eq(M.sourcePath('/Volumes/G/PhotosOld/DSC3.ARW', roots), 'DSC3.ARW', 'prefix is not a root')
	eq(M.sourcePath('/tmp/DSC4.ARW', roots), 'DSC4.ARW', 'outside roots: file name')
	eq(M.sourcePath('/Photos/DSC5.ARW', { '/Photos' }), 'Photos/DSC5.ARW', 'root at top level')
	eq(M.sourcePath('/DSC6.ARW', { '/' }), 'DSC6.ARW', 'volume root has no name')
end

--== sourcePath on Windows ==--
do
	local roots = { 'D:\\Photos', 'C:\\Users\\me\\Pictures\\', 'D:\\Photos\\2024', 'E:\\' }
	eq(M.sourcePath('D:\\Photos\\2023\\Tam\\DSC1.ARW', roots), 'Photos/2023/Tam/DSC1.ARW', 'windows: starts at root name')
	eq(M.sourcePath('C:\\Users\\me\\Pictures\\a.jpg', roots), 'Pictures/a.jpg', 'windows: trailing backslash on root')
	eq(M.sourcePath('D:\\Photos\\2024\\x\\DSC2.ARW', roots), '2024/x/DSC2.ARW', 'windows: longest root wins')
	eq(M.sourcePath('D:\\PhotosOld\\DSC3.ARW', roots), 'DSC3.ARW', 'windows: prefix is not a root')
	eq(M.sourcePath('E:\\Card\\DSC4.ARW', roots), 'DSC4.ARW', 'windows: drive root has no name')
	eq(M.sourcePath('D:\\Photos\\DSC5.ARW', { 'D:\\Photos' }), 'Photos/DSC5.ARW', 'windows: root at top of drive')
	eq(M.sourcePath('\\\\nas\\share\\Photos\\DSC7.ARW', { '\\\\nas\\share\\Photos' }), 'Photos/DSC7.ARW', 'windows: UNC root')
	eq(M.sourcePath('D:/Photos/DSC8.ARW', { 'D:\\Photos' }), 'Photos/DSC8.ARW', 'windows: mixed separators')
end

T.finish()

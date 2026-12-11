--[[----------------------------------------------------------------------------
Info.lua — register Archive Photos and its menu command.
Implementation and design: PublishServiceProvider.lua.
------------------------------------------------------------------------------]]

return {

	LrSdkVersion = 16.0,
	LrSdkMinimumVersion = 10.0,

	LrToolkitIdentifier = 'info.burd.gary.archivephotos',
	LrPluginName = 'Archive Photos',

	LrExportServiceProvider = {
		title = 'Archive Photos',
		file = 'PublishServiceProvider.lua',
	},

	-- Library > Plug-in Extras.
	LrLibraryMenuItems = {
		{
			title = 'Copy Collections into Archive Photos…',
			file = 'CopyCollections.lua',
		},
	},

	VERSION = { major = 0, minor = 7, revision = 0, build = 0 },

}

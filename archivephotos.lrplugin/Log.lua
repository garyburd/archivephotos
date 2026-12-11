--[[----------------------------------------------------------------------------
Log.lua — shared logger.

Log file: ~/Library/Logs/Adobe/Lightroom/LrClassicLogs/archivephotos.log
on macOS, %LOCALAPPDATA%\Adobe\Lightroom\Logs\LrClassicLogs\archivephotos.log
on Windows.
Usage: local log = require 'Log'; log:trace(...) or log:warn(...).
------------------------------------------------------------------------------]]

local LrLogger = import 'LrLogger'

local logger = LrLogger('archivephotos')
logger:enable('logfile')

return logger

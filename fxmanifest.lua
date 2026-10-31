fx_version 'cerulean'
game 'gta5'
author 'Ex'
description 'ExHFSM: deterministic hierarchical state machines and read-only debugger'
version '1.0.0'

dependency 'ox_lib'
shared_script '@ox_lib/init.lua'
shared_script 'shared/runtime.lua'
client_scripts { 'client/main.lua', 'client/debug.lua' }
server_scripts { 'server/main.lua', 'server/debug.lua' }
ui_page 'web/dist/index.html'
files {
    'config/shared.lua', 'shared/core/*.lua',
    'web/dist/index.html', 'web/dist/assets/*',
}

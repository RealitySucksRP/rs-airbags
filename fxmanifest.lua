fx_version 'cerulean'
games { 'gta5', 'gta5enhanced' }
lua54 'yes'

name 'rs-airbags'
author 'RealitySucksRP'
description 'Standalone real-time pneumatic airbag suspension with optional upward Show bounce, wheel-well smoke PTFX, store/mechanic install, and persistent stance'
version '1.0.12'

dependency '/onesync'

shared_scripts {
    'config.lua',
    'shared/cinematic.lua',
}

client_scripts {
    'client/cinematic.lua',
    'client/voice.lua',
    'client/main.lua',
}

server_scripts {
    'server/cinematic.lua',
    'server/main.lua',
}

ui_page 'audio/index.html'

files {
    'audio/index.html',
    'audio/player.js',
    'audio/voices/*.ogg',
    'audio/voices/*.mp3',
    'images/rs_airbag_kit.png',
}

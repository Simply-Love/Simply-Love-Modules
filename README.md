Simply Love Modules
===================

This repository contains extension modules for [Simply Love](https://github.com/Simply-Love/Simply-Love-SM5).
You can install a module by dropping it in the `Modules` folder of your Simply Love installation.

For folder modules, copy the entire module folder there. The entry point is `default.lua`
or a `.lua` file with the same name as the folder; `default.lua` takes priority.


## Module metadata

Modules can add `ModuleInfo` to the table they return:

```lua
local t = {}

t.ModuleInfo = {
    Name = "My Module",
    Description = "What the module does.",
    Author = "Author",
    Version = "1.0.0",
    Updated = "2026-12-14",
    RequiredHosts = { "api.example.com" },
    Requirements = {
        Modules = { "OtherModule.lua", "FolderModule" },
        Game = "ITGmania",
        MinGameVersion = "1.2.0",
        MaxGameVersion = "1.4.0"
    }
}

-- Add the module's screen actors and hooks to t.
return t
```
All fields are optional, so modules without this information will still work.
The ID for a module is the filename or folder name for folder modules.

`Updated` is the displayed last-updated date; use `YYYY-MM-DD`.

You can use this data to also specify requirements for your module such as specific game versions, module dependencies or network hosts.
Dependencies must already be installed; the browser will not install them automatically at this time.

Game version bounds are inclusive and use `major.minor.patch` versions.
Prereleases sort before the corresponding release (`1.4.0-BETA` is below
`1.4.0`); build metadata after `+` is ignored.
`Game` matches `ProductFamily()`.
Requirements are checked by the browser before installation, not by the module loader.
`RequiredHosts` lists network hosts for display; it does not grant permission or
restrict which hosts the module can contact.

## Available modules

For single-file modules, use `Right Click + Save As` on the links below to save them
to your `Modules` folder. For folder modules, follow their setup instructions.

- [Unsupported Module Shop](UnsupportedModuleShop.lua)* - Adds unvetted modules from the `unsupported` branch to the module browser. These modules are unsupported; install them at your own risk.

- [BPM Change Indicator](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/BPMChangeIndicator.lua) - Displays the current BPM during gameplay, including changes in the song's timing.
- [ITL Ranking Sort](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/ITLRankingSort.lua) - Creates ITL Online playlists sorted by locally recorded ranking points.
- [Pacemaker Color](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/PacemakerColor.lua) - Colors the pacemaker to distinguish whether you are ahead or behind. Requires Simply Love 5.9.0 or newer.
- [Screen Switcher](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/ScreenSwitcher.lua) - Writes the current screen name to a file for scene switching in OBS.
- [Twitch Chat](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/TwitchChat.lua)* - Displays Twitch chat within the game. Configure the channel in the file and allow `irc-ws.chat.twitch.tv` in ITGmania's Network Permissions or `HttpAllowHosts` preference.
- [Write Song Info](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/WriteSongInfo.lua) - Writes information about the current song to `Save/SongInfo.txt` for display in OBS.
- [Write Song Info JSON](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/WriteSongInfoJSON/WriteSongInfoJSON.lua) - Writes song and chart information to `Save/SongInfo.json`. See the [setup instructions and example OBS browser source](WriteSongInfoJSON/README.md).
- [Arrow Cloud](ArrowCloud/README.md)* - ArrowCloud is an alternative score tracking service providing score submissions, QR login, & leaderboards
- [SRPG Super Playlist Module 3000](https://raw.githubusercontent.com/CrashCringle12/Simply-Love-Modules/main/SRPGSuperPlaylists3000.lua)* - Generates combined Stamina RPG playlists and adds alphabetical, BPM, difficulty, and duration sorts to the song-selection sort menu. Configure the pack prefix and playlist filenames at the top of the file.

\* [ITGmania](https://www.itgmania.com) Exclusive


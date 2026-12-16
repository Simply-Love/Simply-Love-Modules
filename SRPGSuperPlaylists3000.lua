-- SRPG Super Playlist Generator v1
-- Author: Crash Cringle
-- You can use this module for generating useful playlists for your SRPG packs
-- These mainly just give you various different ways to sort the songs and ways to view them together in the music wheel
-- Without needing to adjust anything on disk yourself.
-- ==============================
-- FAQ: SRPG Menu Strings
-- ==============================
-- "-Allow Combined-": "Combined" or "All" corresponds to all the SRPG songs being shown together in one section/playlist
-- "AutoUpdate Combined": If On, combined playlists regenerate automatically; if Off, use manual regenerate option
-- "All - Include ABC": Adds a section to the Combined playlist for sorting every SRPG song alphabetically
-- "All - Include Default": Adds a section thats in the normal order
-- "All - Show Individ Packs": Whether we should also see each individual pack as a section in this playlist
-- "Regenerate combined playlists": Rebuilds combined playlists immediately.
-- "-Allow Sort Stuffs-": Enables/disables generated sort-playlist features and Sort Current/All entries.
-- "Sorts - Include ABC/BPM/Difficulty/Duration": Controls which sections appear in the combined sorted file.
-- "Regenerate sort playlists": Rebuilds all generated sort files (per-pack and all-pack variants).
-- "Reset to default": Restores all SRPG config toggles to defaults.
-- "Combined Pack": Shows the machine playlist which corresponds to the 'allow combined stuff'. 
-- "Combined Sorted": Loads the combined sorted machine playlist as Preferred sort.
-- "Current - Steps/BPM/ABC/Duration/Difficulty": Applies that sort to the currently selected SRPG pack.
-- "All - Steps/BPM/ABC/Duration/Difficulty": Shows all SRPG packs sorted by that mode.
-- "Sort - Normal": Returns the wheel to normal Series sorting.

-- ==============================
-- CONFIGURATION STARTTTTTTTTTTTTTT
-- ==============================
local playlistFileName = "SRPG 10 Playlist.txt"
local sortsPlaylistFileName = "SRPG 10 Sorts Playlist.txt"
local sortPlaylistsFolder = "SortPlaylists"
local configFileName = "srpg-playlist-config.json"

local packPrefix = "Stamina RPG 10"

local defaultGenerateFiles = {
    mainPlaylist = true,
    sortsPlaylist = true,
    autoUpdateCombinedPlaylist = true,
}

local defaultSections = {
    allAlphabetical = true,
    allDefault = true,
    perPackWildcard = true,
}

local defaultSortsSections = {
    alphabetical = true,
    bpm = true,
    difficulty = true,
    duration = true,
}
-- ==============================
-- CONFIGURATION ENDS!
-- ==============================

local copyFlatTable = function(src)
    local out = {}
    for k, v in pairs(src) do
        out[k] = v
    end
    return out
end

local generateFiles = copyFlatTable(defaultGenerateFiles)
local sections = copyFlatTable(defaultSections)
local sortsSections = copyFlatTable(defaultSortsSections)

-- ==============================
-- The Apples in my Tree
-- ==============================
local lastHashByPath = {}
local generatedOnce = false
local configDirty = false

local CATEGORY_SRPG_CONFIG = "CategorySRPG Config"
local CATEGORY_SRPG_SORTS = "CategorySRPG Sorts"

local MODE_BPM = "bpm"
local MODE_ALPHA = "alphabetical"
local MODE_DURATION = "duration"
local MODE_DIFFICULTY = "difficulty"

local sortModes = {
    { id = MODE_BPM,        label = "BPM" },
    { id = MODE_ALPHA,      label = "Alphabetical" },
    { id = MODE_DURATION,   label = "Duration" },
    { id = MODE_DIFFICULTY, label = "Difficulty" },
}

local sortModeById = {}
for _, mode in ipairs(sortModes) do
    sortModeById[mode.id] = mode
end

-- ==============================
-- The branches holding up the leaves
-- ==============================
local getThemeRoot = function()
    return "/" .. THEME:GetCurrentThemeDirectory()
end

local getOtherDirPath = function(subDir)
    return getThemeRoot() .. "Other/" .. subDir .. "/"
end

local getPlaylistPath = function()
    return getOtherDirPath("Playlists") .. playlistFileName
end

local getSortsPlaylistPath = function()
    return getOtherDirPath("Playlists") .. sortsPlaylistFileName
end

local getSortPlaylistPath = function(fileName)
    return getOtherDirPath(sortPlaylistsFolder) .. fileName
end

local getConfigPath = function()
    return getThemeRoot() .. "Other/" .. configFileName
end

local getMachinePlaylistPathFromName = function(nameWithoutExt)
    return THEME:GetPathO("", "Playlists/" .. nameWithoutExt .. ".txt")
end

local sanitizeFileName = function(name)
    return tostring(name or "")
        :gsub("[<>:\"/\\|%?%*]", "_")
        :gsub("%s+$", "")
end

local getCurrentSortFileName = function(packName, modeId)
    local mode = sortModeById[modeId]
    if not mode then return nil end
    return sanitizeFileName(packName) .. " - Sort " .. mode.label .. ".txt"
end

local getAllSortFileName = function(modeId)
    local mode = sortModeById[modeId]
    if not mode then return nil end
    return "SRPG 10 - All - " .. mode.label .. ".txt"
end

-- ==============================
-- probably a bit overkill but let's be robust
-- ==============================
local getRelativeSongPath = function(song)
    local arr = split("/", song:GetSongDir())
    if arr[3] and arr[4] then
        return arr[3] .. "/" .. arr[4]
    end
    return nil
end

local stripPrefixTags = function(title)
    if type(title) ~= "string" then return "" end

    local stripped = title
    while true do
        local nextTitle, count = stripped:gsub("^%s*%b[]%s*", "", 1)
        if count == 0 then break end
        stripped = nextTitle
    end

    stripped = stripped:gsub("^%s+", "")
    if stripped == "" then return title end

    return stripped
end

local isMatchingPack = function(groupName)
    if type(groupName) ~= "string" then return false end
    return groupName:lower():find("^" .. packPrefix:lower()) ~= nil
end

local collectMatchingPacksInOrder = function()
    local packs = {}
    for _, groupName in ipairs(SONGMAN:GetSongGroupNames()) do
        if isMatchingPack(groupName) then
            packs[#packs+1] = groupName
        end
    end
    return packs
end

local collectSongsForPacks = function(packs)
    local allSongs = {}
    local songsByPack = {}

    for _, packName in ipairs(packs) do
        local packSongs = {}

        for _, song in ipairs(SONGMAN:GetSongsInGroup(packName)) do
            local relativePath = getRelativeSongPath(song)
            if relativePath then
                local bpmDisplay = song:GetDisplayBpms()
                local minBpm = (bpmDisplay and bpmDisplay[1]) or 0
                local maxBpm = (bpmDisplay and bpmDisplay[2]) or minBpm
                local fullTitle = song:GetDisplayFullTitle() or ""

                local info = {
                    Path = relativePath,
                    PackName = packName,
                    FullTitle = fullTitle,
                    FullTitleSort = fullTitle:lower(),
                    AlphaTitleSort = stripPrefixTags(fullTitle):lower(),
                    MinBpm = minBpm,
                    MaxBpm = maxBpm,
                    Duration = song:MusicLengthSeconds() or 0,
                }

                allSongs[#allSongs+1] = info
                packSongs[#packSongs+1] = info
            end
        end

        songsByPack[packName] = packSongs
    end

    return allSongs, songsByPack
end

local copySongs = function(songs)
    local out = {}
    for _, song in ipairs(songs) do
        out[#out+1] = song
    end
    return out
end

local compareAlpha = function(a, b)
    if a.AlphaTitleSort == b.AlphaTitleSort then
        return a.FullTitleSort < b.FullTitleSort
    end
    return a.AlphaTitleSort < b.AlphaTitleSort
end

local compareBpm = function(a, b)
    if a.MinBpm == b.MinBpm then
        if a.MaxBpm == b.MaxBpm then
            return compareAlpha(a, b)
        end
        return a.MaxBpm < b.MaxBpm
    end
    return a.MinBpm < b.MinBpm
end

local compareDuration = function(a, b)
    if a.Duration == b.Duration then
        return compareAlpha(a, b)
    end
    return a.Duration < b.Duration
end

local getSongsForMode = function(songs, modeId)
    if modeId == MODE_DIFFICULTY then
        return songs
    end

    local out = copySongs(songs)

    if modeId == MODE_BPM then
        table.sort(out, compareBpm)
    elseif modeId == MODE_ALPHA then
        table.sort(out, compareAlpha)
    elseif modeId == MODE_DURATION then
        table.sort(out, compareDuration)
    end

    return out
end

-- ==============================
-- Playlist text builders
-- ==============================
local appendSection = function(lines, sectionName, songPaths)
    if #songPaths == 0 then return end

    lines[#lines+1] = ("---%s"):format(sectionName)
    for _, songPath in ipairs(songPaths) do
        lines[#lines+1] = songPath
    end
    lines[#lines+1] = ""
end

local collectPaths = function(songs)
    local paths = {}
    for _, song in ipairs(songs) do
        paths[#paths+1] = song.Path
    end
    return paths
end

local buildMainPlaylistString = function(packs, allSongs)
    local lines = {}

    if sections.allAlphabetical then
        appendSection(lines, "All Stamina RPG 10 Songs (Alphabetical)", collectPaths(getSongsForMode(allSongs, MODE_ALPHA)))
    end

    if sections.allDefault then
        appendSection(lines, "All Stamina RPG 10 Songs (Default)", collectPaths(getSongsForMode(allSongs, MODE_DIFFICULTY)))
    end

    if sections.perPackWildcard then
        for _, packName in ipairs(packs) do
            appendSection(lines, ("%s (Default)"):format(packName), {packName .. "/*"})
        end
    end

    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local buildSortsPlaylistString = function(allSongs)
    local lines = {}

    if sortsSections.alphabetical then
        appendSection(lines, "All Stamina RPG 10 Songs (Alphabetical)", collectPaths(getSongsForMode(allSongs, MODE_ALPHA)))
    end

    if sortsSections.bpm then
        appendSection(lines, "All Stamina RPG 10 Songs (BPM)", collectPaths(getSongsForMode(allSongs, MODE_BPM)))
    end

    if sortsSections.difficulty then
        appendSection(lines, "All Stamina RPG 10 Songs (Difficulty / Default)", collectPaths(getSongsForMode(allSongs, MODE_DIFFICULTY)))
    end

    if sortsSections.duration then
        appendSection(lines, "All Stamina RPG 10 Songs (Duration)", collectPaths(getSongsForMode(allSongs, MODE_DURATION)))
    end

    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local buildCurrentPackSortString = function(packName, songs, modeId)
    local lines = {}
    appendSection(lines, ("%s (%s)"):format(packName, sortModeById[modeId].label), collectPaths(getSongsForMode(songs, modeId)))
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local buildAllPackSortString = function(packs, songsByPack, modeId)
    local lines = {}
    local modeLabel = sortModeById[modeId].label

    for _, packName in ipairs(packs) do
        appendSection(lines, ("%s (%s)"):format(packName, modeLabel), collectPaths(getSongsForMode(songsByPack[packName] or {}, modeId)))
    end

    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

-- ==============================
-- This is the ole meat and potatoes
-- ==============================
local writePlaylistIfChanged = function(path, playlistText, errorLabel)
    local hash = BinaryToHex(CRYPTMAN:SHA1String(playlistText))

    if lastHashByPath[path] == hash then
        if FILEMAN:DoesFileExist(path) then
            local onDiskText = lua.ReadFile(path)
            if onDiskText == playlistText then
                return true
            end
        end
    end

    local file = RageFileUtil.CreateRageFile()
    if file:Open(path, 2) then
        file:Write(playlistText)
        file:Close()
        file:destroy()
        lastHashByPath[path] = hash
        return true
    end

    SM("Could not open '" .. path .. "' to write " .. errorLabel .. ".")
    return false
end

local ensureSortPlaylistsDirExists = function()
    local path = getOtherDirPath(sortPlaylistsFolder)
    if not FILEMAN:DoesFileExist(path) then
        -- Directory is also created in the repository, this is a runtime safety net.
        FILEMAN:GetDirListing(path)
    end
end

local saveConfig = function()
    local path = getConfigPath()
    local payload = {
        generateFiles = generateFiles,
        sections = sections,
        sortsSections = sortsSections,
    }

    local file = RageFileUtil.CreateRageFile()
    if file:Open(path, 2) then
        file:Write(JsonEncode(payload, true))
        file:Close()
        file:destroy()
        return true
    end

    SM("Could not open '" .. path .. "' to write SRPG config.")
    return false
end

local applyConfigSection = function(target, defaults, incoming)
    for key, defaultValue in pairs(defaults) do
        if type(incoming) == "table" and type(incoming[key]) == "boolean" then
            target[key] = incoming[key]
        else
            target[key] = defaultValue
        end
    end
end

local loadConfig = function()
    local path = getConfigPath()
    if not FILEMAN:DoesFileExist(path) then
        applyConfigSection(generateFiles, defaultGenerateFiles, nil)
        applyConfigSection(sections, defaultSections, nil)
        applyConfigSection(sortsSections, defaultSortsSections, nil)
        saveConfig()
        return
    end

    local file = RageFileUtil.CreateRageFile()
    local data = nil
    if file:Open(path, 1) then
        data = JsonDecode(file:Read())
        file:Close()
    end
    file:destroy()

    if type(data) ~= "table" then
        applyConfigSection(generateFiles, defaultGenerateFiles, nil)
        applyConfigSection(sections, defaultSections, nil)
        applyConfigSection(sortsSections, defaultSortsSections, nil)
        saveConfig()
        return
    end

    applyConfigSection(generateFiles, defaultGenerateFiles, data.generateFiles)
    applyConfigSection(sections, defaultSections, data.sections)
    applyConfigSection(sortsSections, defaultSortsSections, data.sortsSections)
end

local resetConfigToDefaults = function()
    applyConfigSection(generateFiles, defaultGenerateFiles, nil)
    applyConfigSection(sections, defaultSections, nil)
    applyConfigSection(sortsSections, defaultSortsSections, nil)
end

-- ==============================
-- GeneratorREX was a great show
-- ==============================
local generateConfiguredPlaylists = function(force)
    if not force and not generateFiles.autoUpdateCombinedPlaylist then
        return false
    end

    local packs = collectMatchingPacksInOrder()
    if #packs == 0 then return false end

    local allSongs = collectSongsForPacks(packs)

    if generateFiles.mainPlaylist then
        local text = buildMainPlaylistString(packs, allSongs)
        if text then
            writePlaylistIfChanged(getPlaylistPath(), text, playlistFileName)
        end
    end

    if generateFiles.sortsPlaylist then
        local text = buildSortsPlaylistString(allSongs)
        if text then
            writePlaylistIfChanged(getSortsPlaylistPath(), text, sortsPlaylistFileName)
        end
    end

    if force then
        configDirty = false
    end

    return true
end

local generateSortPlaylists = function(force)
    if not force and generatedOnce then
        return true
    end

    local packs = collectMatchingPacksInOrder()
    if #packs == 0 then return false end

    local _, songsByPack = collectSongsForPacks(packs)

    ensureSortPlaylistsDirExists()

    for _, mode in ipairs(sortModes) do
        local allFileName = getAllSortFileName(mode.id)
        local allText = buildAllPackSortString(packs, songsByPack, mode.id)
        if allFileName and allText then
            writePlaylistIfChanged(getSortPlaylistPath(allFileName), allText, allFileName)
        end

        for _, packName in ipairs(packs) do
            local currentFileName = getCurrentSortFileName(packName, mode.id)
            local currentText = buildCurrentPackSortString(packName, songsByPack[packName] or {}, mode.id)
            if currentFileName and currentText then
                writePlaylistIfChanged(getSortPlaylistPath(currentFileName), currentText, currentFileName)
            end
        end
    end

    return true
end

local regenerateEverything = function()
    local okA = generateConfiguredPlaylists(true)
    local okB = generateSortPlaylists(true)
    generatedOnce = okA or okB

    if okA or okB then
        SM("SRPG playlists regenerated.")
    else
        SM("No packs found that match '" .. packPrefix .. "'.")
    end
end

local bootstrapGeneration = function()
    if generatedOnce then return end
    local okA = generateConfiguredPlaylists(false)
    local okB = generateSortPlaylists(false)
    generatedOnce = okA or okB
end

-- ==============================
-- Integration by Sorts
-- ==============================
local getSortMenuContext = function()
    local screen = SCREENMAN:GetTopScreen()
    if not screen then return nil end

    local overlay = screen:GetChild("Overlay")
    if not overlay then return nil end

    local sortmenu = overlay:GetChild("SortMenu")
    if not sortmenu then return nil end

    return {
        screen = screen,
        overlay = overlay,
        sortmenu = sortmenu,
    }
end

local toggleLabel = function(flag)
    if flag then return "Toggle - On" end
    return "Toggle - Off"
end

local buildConfigSubOptions = function()
    local options = {
        {{toggleLabel(generateFiles.mainPlaylist), "-Allow Combined-"}},
    }

    if generateFiles.mainPlaylist then
        options[#options+1] = {{toggleLabel(generateFiles.autoUpdateCombinedPlaylist), "AutoUpdate Combined"}}

        options[#options+1] = {{toggleLabel(sections.allAlphabetical), "All - Include ABC"}}
        options[#options+1] = {{toggleLabel(sections.allDefault), "All - Include Default"}}
        options[#options+1] = {{toggleLabel(sections.perPackWildcard), "All - Show Individ Packs"}}

        if not generateFiles.autoUpdateCombinedPlaylist then
            options[#options+1] = {{"Action", "Regenerate combined playlists"}}
        end
    end
    options[#options+1] = {{toggleLabel(generateFiles.sortsPlaylist), "-Allow Sort Stuffs-"}}
    if generateFiles.sortsPlaylist then
        options[#options+1] = {{toggleLabel(sortsSections.alphabetical), "Sorts - Include ABC"}}
        options[#options+1] = {{toggleLabel(sortsSections.bpm), "Sorts - Include BPM"}}
        options[#options+1] = {{toggleLabel(sortsSections.difficulty), "Sorts - Include Difficulty"}}
        options[#options+1] = {{toggleLabel(sortsSections.duration), "Sorts - Include Duration"}}
    end

    options[#options+1] = {{"Action", "Regenerate sort playlists"}}
    options[#options+1] = {{"Action", "Reset to default"}}

    return options
end

local buildSortsSubOptions = function()
    local options = {}

    if generateFiles.mainPlaylist then
        options[#options+1] = {{"SRPG - View", "Combined Pack"}}
    end

    if generateFiles.sortsPlaylist then
        options[#options+1] = {{"SRPG - View", "Combined Sorted"}}

        options[#options+1] = {{"SRPG - Sort Current", "Current - BPM"}}
        options[#options+1] = {{"SRPG - Sort Current", "Current - ABC"}}
        options[#options+1] = {{"SRPG - Sort Current", "Current - Duration"}}
        options[#options+1] = {{"SRPG - Sort Current", "Current - Difficulty"}}

        options[#options+1] = {{"SRPG - Sort All", "All - BPM"}}
        options[#options+1] = {{"SRPG - Sort All", "All - ABC"}}
        options[#options+1] = {{"SRPG - Sort All", "All - Duration"}}
        options[#options+1] = {{"SRPG - Sort All", "All - Difficulty"}}
    end

    options[#options+1] = {{"SRPG", "Sort - Normal"}}

    return options
end

local reinjectSortMenuOptions = function()
    local ctx = getSortMenuContext()
    if not ctx then return end

    local wheelOptions = ctx.sortmenu.wheel_options
    if type(wheelOptions) ~= "table" then return end

    for i = #wheelOptions, 1, -1 do
        local option = wheelOptions[i]
        if option and option[1] and option[1][1] == "" then
            local categoryName = option[1][2]
            if categoryName == CATEGORY_SRPG_CONFIG or categoryName == CATEGORY_SRPG_SORTS then
                table.remove(wheelOptions, i)
            end
        end
    end

    local insertIndex = #wheelOptions + 1
    for i = 1, #wheelOptions do
        local option = wheelOptions[i]
        if option and option[1] and option[1][2] == "CategoryPlaylists" then
            insertIndex = i
            break
        end
    end

    table.insert(wheelOptions, insertIndex, {
        {"", CATEGORY_SRPG_CONFIG},
        buildConfigSubOptions(),
    })

    table.insert(wheelOptions, insertIndex + 1, {
        {"", CATEGORY_SRPG_SORTS},
        buildSortsSubOptions(),
    })

    if ctx.sortmenu:GetVisible() then
        ctx.sortmenu:playcommand("AssessAvailableChoices")
    end
end

local applyPreferredFromPath = function(path)
    local ctx = getSortMenuContext()
    if not ctx then return end

    if not FILEMAN:DoesFileExist(path) then
        SM("Playlist not found: " .. path)
        return
    end

    SONGMAN:SetPreferredSongs(path, true)
    if SONGMAN:GetPreferredSortSongs() then
        ctx.overlay:queuecommand("DirectInputToEngine")
        ctx.screen:GetMusicWheel():ChangeSort("SortOrder_Preferred")
    end
end

local applyCombinedMachinePlaylist = function(nameWithoutExt)
    local path = getMachinePlaylistPathFromName(nameWithoutExt)

    if not FILEMAN:DoesFileExist(path) then
        local generated = generateConfiguredPlaylists(true)
        if generated then
            path = getMachinePlaylistPathFromName(nameWithoutExt)
        end
    end

    if FILEMAN:DoesFileExist(path) then
        applyPreferredFromPath(path)
        return true
    end

    return false
end

local getCurrentSrpgPack = function()
    local ctx = getSortMenuContext()
    if not ctx then return nil end

    local wheel = ctx.screen:GetMusicWheel()
    if not wheel then return nil end

    local selectedType = wheel:GetSelectedType()

    if selectedType == "WheelItemDataType_Section" then
        local section = wheel:GetSelectedSection()
        if isMatchingPack(section) then
            return section
        end
    elseif selectedType == "WheelItemDataType_Song" then
        local song = GAMESTATE:GetCurrentSong()
        if song and isMatchingPack(song:GetGroupName()) then
            return song:GetGroupName()
        end
    end

    return nil
end

local applyCurrentSort = function(modeId)
    local packName = getCurrentSrpgPack()
    if not packName then
        SM("Select a Stamina RPG 10 pack or song first.")
        return
    end

    local fileName = getCurrentSortFileName(packName, modeId)
    if not fileName then return end

    applyPreferredFromPath(getSortPlaylistPath(fileName))
end

local applyAllSort = function(modeId)
    local fileName = getAllSortFileName(modeId)
    if not fileName then return end

    applyPreferredFromPath(getSortPlaylistPath(fileName))
end

local applyNormalSort = function()
    local ctx = getSortMenuContext()
    if not ctx then return end

    MESSAGEMAN:Broadcast("Sort", { order = "Series" })
    MESSAGEMAN:Broadcast("ResetHeaderText")
    ctx.overlay:queuecommand("DirectInputToEngine")
end

local setConfigDirty = function()
    configDirty = true
    saveConfig()
    reinjectSortMenuOptions()
end

local registerCustomFunctions = function()
    local ctx = getSortMenuContext()
    if not ctx then return end

    local fn = ctx.sortmenu.custom_functions
    if type(fn) ~= "table" then return end

    fn["All - Include ABC"] = function()
        sections.allAlphabetical = not sections.allAlphabetical
        setConfigDirty()
    end

    fn["All - Include Default"] = function()
        sections.allDefault = not sections.allDefault
        setConfigDirty()
    end

    fn["All - Show Individ Packs"] = function()
        sections.perPackWildcard = not sections.perPackWildcard
        setConfigDirty()
    end

    fn["-Allow Combined-"] = function()
        generateFiles.mainPlaylist = not generateFiles.mainPlaylist
        setConfigDirty()
    end

    fn["AutoUpdate Combined"] = function()
        generateFiles.autoUpdateCombinedPlaylist = not generateFiles.autoUpdateCombinedPlaylist
        setConfigDirty()
    end

    fn["-Allow Sort Stuffs-"] = function()
        generateFiles.sortsPlaylist = not generateFiles.sortsPlaylist
        setConfigDirty()
    end

    fn["Sorts - Include ABC"] = function()
        sortsSections.alphabetical = not sortsSections.alphabetical
        setConfigDirty()
    end

    fn["Sorts - Include BPM"] = function()
        sortsSections.bpm = not sortsSections.bpm
        setConfigDirty()
    end

    fn["Sorts - Include Difficulty"] = function()
        sortsSections.difficulty = not sortsSections.difficulty
        setConfigDirty()
    end

    fn["Sorts - Include Duration"] = function()
        sortsSections.duration = not sortsSections.duration
        setConfigDirty()
    end

    fn["Regenerate sort playlists"] = function()
        regenerateEverything()
        reinjectSortMenuOptions()
    end

    fn["Regenerate combined playlists"] = function()
        if generateConfiguredPlaylists(true) then
            configDirty = false
            saveConfig()
            SM("Combined playlists regenerated.")
        else
            SM("No packs found that match '" .. packPrefix .. "'.")
        end
        reinjectSortMenuOptions()
    end

    fn["Reset to default"] = function()
        resetConfigToDefaults()
        configDirty = true
        saveConfig()
        reinjectSortMenuOptions()
        SM("SRPG config reset to defaults.")
    end

    fn["Combined Pack"] = function()
        if configDirty then
            SM("Config changed. Regenerate sort playlists to apply.")
        end
        local ok = applyCombinedMachinePlaylist(playlistFileName:gsub("%.txt$", ""))
        if not ok then
            SM("Combined playlist file not found.")
        end
    end

    fn["Combined Sorted"] = function()
        if configDirty then
            SM("Config changed. Regenerate sort playlists to apply.")
        end
        local ok = applyCombinedMachinePlaylist(sortsPlaylistFileName:gsub("%.txt$", ""))
        if not ok then
            SM("Combined sorted playlist file not found.")
        end
    end

    fn["Current - BPM"] = function() applyCurrentSort(MODE_BPM) end
    fn["Current - ABC"] = function() applyCurrentSort(MODE_ALPHA) end
    fn["Current - Duration"] = function() applyCurrentSort(MODE_DURATION) end
    fn["Current - Difficulty"] = function() applyCurrentSort(MODE_DIFFICULTY) end

    fn["All - BPM"] = function() applyAllSort(MODE_BPM) end
    fn["All - ABC"] = function() applyAllSort(MODE_ALPHA) end
    fn["All - Duration"] = function() applyAllSort(MODE_DURATION) end
    fn["All - Difficulty"] = function() applyAllSort(MODE_DIFFICULTY) end

    fn["Sort - Normal"] = function() applyNormalSort() end
end

local initializeSRPGSortIntegration = function()
    loadConfig()
    bootstrapGeneration()
    registerCustomFunctions()
    reinjectSortMenuOptions()
end

local t = {}
t.ModuleInfo = {
    Name = "SRPG Super Playlist Module 3000",
    Description = "Generates Stamina RPG playlists and adds configurable alphabetical, BPM, difficulty, and duration sorts to the song-selection menu.",
    Author = "Crash Cringle",
    Version = "1.0.0",
    Updated = "2026-12-14",
    Requirements = { Game = "ITGmania" }
}

t["ScreenSelectMusic"] = Def.ActorFrame {
    TryInitCommand=function(self)
        if getSortMenuContext() then
            initializeSRPGSortIntegration()
        else
            self:sleep(0.1):queuecommand("TryInit")
        end
    end,
    ModuleCommand=function(self)
        self:queuecommand("TryInit")
    end
}

return t

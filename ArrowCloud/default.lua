local module = {}
module.ModuleInfo = {
	Name = "Arrow Cloud",
	Description = "ArrowCloud is an alternative score tracking service providing score submissions, QR login, & leaderboards",
	Author = "Arrow Cloud contributors",
	Version = "1.0.0",
	Updated = "2026-12-15",
	RequiredHosts = { "api.arrowcloud.dance", "assets.arrowcloud.dance" },
	Requirements = { Game = "ITGmania" }
}

local path = "/" .. THEME:GetCurrentThemeDirectory():gsub("^/+", "") .. "Modules/ArrowCloud/"
if FILEMAN:DoesFileExist(path:gsub("ArrowCloud/$", "ArrowCloud.lua")) then
	Trace("[ArrowCloud] Remove the legacy Modules/ArrowCloud.lua before enabling the folder module.")
	return module
end
local registrations, submission = assert(loadfile(path .. "Submission.lua"))()
local context = {
	Path=path, ReadProfile=submission.ReadProfile, EventPages=submission.EventPages, Requests={}, Cache={},
	SettingsPath="Save/ArrowCloudModule.ini", Keys={}
}
local themePreferences = SL_CustomPrefs and type(SL_CustomPrefs.Get) == "function" and SL_CustomPrefs.Get() or {}
function context.ThemePreference(name, fallback)
	if themePreferences[name] then return ThemePrefs.Get(name) end
	return fallback
end
context.Font = context.ThemePreference("ThemeFont", "Common") .. " Normal"
local settings = FILEMAN:DoesFileExist(context.SettingsPath) and IniFile.ReadFile(context.SettingsPath) or {}
context.ShowResultDialogs = not settings.ArrowCloud or settings.ArrowCloud.ShowResultDialogs ~= "0"
function context.SaveSettings()
	IniFile.WriteFile(context.SettingsPath, {ArrowCloud={
		HideGrooveStats=context.HideGrooveStats and "1" or "0",
		ShowResultDialogs=context.ShowResultDialogs and "1" or "0"
	}})
end
if settings.ArrowCloud and settings.ArrowCloud.HideGrooveStats ~= nil then
	context.HideGrooveStats = settings.ArrowCloud.HideGrooveStats == "1"
else
	context.HideGrooveStats = context.ThemePreference("HideGrooveStats", false)
end

function context.RefreshProfiles()
	SL.ArrowCloud = SL.ArrowCloud or {}
	SL.ArrowCloud.Module = context
	for _, player in ipairs(PlayerNumber) do
		local pn = ToEnumShortString(player)
		if SL[pn] then SL[pn].ArrowCloudApiKey = context.ReadProfile(player).apiKey or "" end
	end
end

function context.GetActor(parent, name)
	if not parent or type(parent.GetChild) ~= "function" then return end
	local child = parent:GetChild(name)
	if child and type(child.GetChild) == "function" then return child end
end

function context.FindActor(parent, name)
	local child = context.GetActor(parent, name)
	if child then return child, parent end
	if parent and type(parent.GetChildren) == "function" then
		for _, item in pairs(parent:GetChildren()) do
			if type(item.GetChildren) == "function" then
				local found, owner = context.FindActor(item, name)
				if found then return found, owner end
			end
		end
	end
end

function context.Redirect(redirected)
	for _, player in ipairs(PlayerNumber) do SCREENMAN:set_input_redirected(player, redirected) end
end

function context.ChartReady(player)
	local pn = ToEnumShortString(player)
	local steps = GAMESTATE:GetCurrentSteps(player)
	local streams = SL[pn] and SL[pn].Streams
	return steps and streams and streams.Filename == steps:GetFilename() and
		streams.StepsType == ToEnumShortString(steps:GetStepsType()):gsub("_", "-"):lower() and
		streams.Difficulty == ToEnumShortString(steps:GetDifficulty()) and
		streams.Description == steps:GetDescription()
end

function context.RequestBoards(screen, player, limit, callback)
	local pn = ToEnumShortString(player)
	local profile = context.ReadProfile(player)
	if context.Keys[pn] ~= profile.apiKey then context.Cache={}; context.Keys[pn]=profile.apiKey end
	local hash = SL[pn] and SL[pn].Streams and SL[pn].Streams.Hash
	local song, steps = GAMESTATE:GetCurrentSong(), GAMESTATE:GetCurrentSteps(player)
	if not song or not steps then callback(nil, "No Chart Selected"); return end
	if not profile.apiKey or profile.apiKey == "" then callback(nil, "Log in to Arrow Cloud"); return end
	if not hash or hash == "" then callback(nil, "Chart Unsupported"); return end
	local key = pn .. ":" .. hash .. ":" .. limit
	local cached = context.Cache[key]
	if cached then callback(cached); return end
	local request
	request = NETWORK:HttpRequest{
		url="https://api.arrowcloud.dance/v1/chart/" .. hash .. "/leaderboards?limit=" .. limit,
		method="GET", headers={ Authorization="Bearer " .. profile.apiKey },
		connectTimeout=6, transferTimeout=10,
		onResponse=function(response)
			context.Requests[request] = nil
			if SCREENMAN:GetTopScreen() ~= screen or not GAMESTATE:IsHumanPlayer(player) then return end
			if GAMESTATE:GetCurrentSong() ~= song or GAMESTATE:GetCurrentSteps(player) ~= steps or
				context.ReadProfile(player).apiKey ~= profile.apiKey then return end
			local currentHash = SL[pn] and SL[pn].Streams and SL[pn].Streams.Hash
			if currentHash ~= hash then return end
			if response.error or response.statusCode ~= 200 then
				local blocked = response.error and ToEnumShortString(response.error) == "Blocked"
				callback(nil, blocked and "Allow api.arrowcloud.dance in Network Permissions" or "Failed to Load")
				return
			end
			local ok, body = pcall(JsonDecode, response.body)
			if not ok or type(body) ~= "table" or type(body.leaderboards) ~= "table" then callback(nil, "Failed to Load"); return end
			local boards = {}
			for _, board in ipairs(body.leaderboards) do
				if type(board) == "table" and (board.type == "ITG" or board.type == "EX" or board.type == "HardEX") and type(board.scores) == "table" then
					boards[#boards+1] = board
				end
			end
			context.Cache[key] = boards
			callback(boards, #boards == 0 and "No Scores Yet" or nil)
		end
	}
	context.Requests[request] = true
	return request
end

function context.CancelRequests()
	for request in pairs(context.Requests) do request:Cancel() end
	context.Requests = {}
	context.Cache = {}
end

local function InstallUI(self)
	local screen = SCREENMAN:GetTopScreen()
	context.RefreshProfiles()
	if not context.GetActor(screen, "ArrowCloudUI") then
		screen:AddChildFromPath(path .. "UI.lua")
		local ui = context.GetActor(screen, "ArrowCloudUI")
		if ui then screen:SortByDrawOrder(); ui:playcommand("Activate") end
	end
end

-- Module actors live on ScreenSystemLayer. Clean up their screen-specific
-- state explicitly when the target screen changes, including stacked screens.
for name, actor in pairs(registrations) do
	if name == "ScreenEvaluationStage" or name == "ScreenEvaluationNonstop" then
		actor[#actor+1] = submission.RetryActor()
	end
	local target = name
	local enter = actor.ModuleCommand
	local ownerChanged = actor.ScreenChangedMessageCommand
	actor.ModuleCommand = function(self)
		self.ownerScreen = SCREENMAN:GetTopScreen()
		context.RefreshProfiles()
		if target == "ScreenSelectMusic" then InstallUI(self) end
		if enter then enter(self) end
	end
	actor.ScreenChangedMessageCommand = function(self)
		if ownerChanged then ownerChanged(self) end
		if self.ownerScreen and SCREENMAN:GetTopScreen() ~= self.ownerScreen then
			self:playcommand("Off")
			self.ownerScreen = nil
			self:stoptweening()
		end
	end
	module[name] = actor
end

module.ScreenGameplay = Def.Actor{ ModuleCommand=InstallUI }

-- Evaluation's pane loader owns positioning and left/right navigation.
module.ScreenEvaluationStage.EvaluationPanesMessageCommand=function(self, params)
	if SL.Global.GameMode == "Casual" or GAMESTATE:IsCourseMode() then return end
	for _, definition in ipairs(params.Panes) do
		if definition.Name == "ArrowCloudScores" then return end
	end
	context.RefreshProfiles()
	params.Panes[#params.Panes+1] = {
		Name="ArrowCloudScores",
		Load=function(args)
			return LoadActor(path .. "Board.lua", {Player=args[1], Evaluation=true})
		end
	}
end

-- Group the actions using Simply Love's sort-menu extension tables.
local login = module.ScreenSelectMusic
local installLogin = login.InstallSortMenuHookCommand
login.InstallSortMenuHookCommand = function(self)
	if installLogin then installLogin(self) end
	local screen = SCREENMAN:GetTopScreen()
	local menu = context.GetActor(context.GetActor(screen, "Overlay"), "SortMenu")
	if not menu or not menu.wheel_options then return end
	-- The submission module registers the login callback and a standalone row.
	-- Keep its callback; the category below supplies the row.
	for i=#menu.wheel_options,1,-1 do
		local option = menu.wheel_options[i]
		if option[1][1] == "ArrowCloud" and option[1][2] == "Login / Re-link" then
			table.remove(menu.wheel_options, i)
		end
	end
	menu.custom_functions["Leaderboards"] = function()
		screen:GetChild("Overlay"):playcommand("DirectInputToEngine")
		local ui = context.GetActor(screen, "ArrowCloudUI")
		if ui then ui:queuecommand("OpenLeaderboard") end
	end
	menu.custom_functions["Toggle GrooveStats"] = function()
		context.HideGrooveStats = not context.HideGrooveStats
		context.SaveSettings()
		screen:GetChild("Overlay"):playcommand("DirectInputToEngine")
		MESSAGEMAN:Broadcast("ArrowCloudSettingsChanged")
	end
	menu.custom_functions["Toggle Result Dialogs"] = function()
		context.ShowResultDialogs = not context.ShowResultDialogs
		context.SaveSettings()
		screen:GetChild("Overlay"):playcommand("DirectInputToEngine")
	end
	if not menu.arrowCloudUIInstalled then
		menu.arrowCloudUIInstalled = true
		menu.wheel_options[#menu.wheel_options+1] = {
			{"", "CategoryArrowCloud"},
			{
				{{"ArrowCloud", "Login / Re-link"}, submission.EligibleLogin},
				{{"ArrowCloud", "Leaderboards"}, function() return GAMESTATE:GetCurrentSong() ~= nil end},
				{{"ArrowCloud", "Toggle GrooveStats"}},
				{{"ArrowCloud", "Toggle Result Dialogs"}}
			}
		}
	end
end

return module

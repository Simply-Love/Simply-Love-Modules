local context = SL.ArrowCloud.Module
local screen = SCREENMAN:GetTopScreen()
local gameplay = screen:GetName() == "ScreenGameplay"
local callback
local modalOpen = false
local attached = {}

local function Close(self)
	local wasOpen = modalOpen
	modalOpen = false
	self:GetChild("Leaderboard"):visible(false):playcommand("Off")
	if callback then screen:RemoveInputCallback(callback); callback=nil end
	if wasOpen and SCREENMAN:GetTopScreen() == screen then context.Redirect(false) end
end

local function AttachScoreboxes(self)
	if not gameplay and (GAMESTATE:IsCourseMode() or context.ThemePreference("MusicWheelGS", "Scorebox") ~= "Scorebox") then return end
	for _, player in ipairs(gameplay and GAMESTATE:GetHumanPlayers() or PlayerNumber) do
		local pn = ToEnumShortString(player)
		local original, parent
		if gameplay then
			original, parent = context.FindActor(context.GetActor(screen, "Underlay"), "ScoreBox" .. pn)
		end
		if gameplay and not parent then
			local pane = context.FindActor(context.GetActor(screen, "Underlay"), "StepStatsPane" .. pn)
			parent = context.GetActor(pane, "BannerAndData")
		elseif not gameplay then
			local overlay = context.GetActor(screen, "Overlay")
			-- Keep the boxes below the sort menu and other theme overlays.
			parent = context.GetActor(overlay, "PerPlayer") or context.GetActor(overlay, "PaneDisplayMaster")
			original = context.GetActor(parent, "ScoreBox" .. pn)
		end
		if parent and not context.GetActor(parent, pn .. "ArrowCloudScorebox") then
			context.Attachment = { Player=player, Original=original, Gameplay=gameplay }
			parent:AddChildFromPath(context.Path .. "Scorebox.lua")
			context.Attachment = nil
			local box = context.GetActor(parent, pn .. "ArrowCloudScorebox")
			if box then
				if original then
					original:playcommand("Off")
					parent:RemoveChild("ScoreBox" .. pn)
				end
				attached[#attached+1] = box
				box:playcommand("On")
			end
		end
	end
end

local af = Def.ActorFrame{
	Name="ArrowCloudUI",
	InitCommand=function(self) self:draworder(110) end,
	ActivateCommand=function(self)
		AttachScoreboxes(self)
	end,
	OpenLeaderboardCommand=function(self)
		-- Let the sort menu finish restoring its own input first.
		self:sleep(0.05):queuecommand("ShowLeaderboard")
	end,
	ShowLeaderboardCommand=function(self)
		if modalOpen or SCREENMAN:GetTopScreen() ~= screen then return end
		modalOpen = true
		SOUND:StopMusic()
		context.Redirect(true)
		self:GetChild("Leaderboard"):visible(true):playcommand("On")
		callback = function(event)
			if not modalOpen or SCREENMAN:GetTopScreen() ~= screen then return false end
			context.Redirect(true)
			if event.type ~= "InputEventType_FirstPress" then return true end
			local button = event.GameButton
			if button == "Start" or button == "Back" or button == "Select" or
				(event.DeviceInput and event.DeviceInput.button == "DeviceButton_escape") then
				Close(self)
				return true
			end
			if event.PlayerNumber and GAMESTATE:IsHumanPlayer(event.PlayerNumber) then
				local direction = (button == "MenuLeft" or button == "Left") and -1 or
					((button == "MenuRight" or button == "Right") and 1 or nil)
				if direction then
					local board = self:GetChild("Leaderboard"):GetChild(ToEnumShortString(event.PlayerNumber) .. "ArrowCloudLeaderboard")
					board:playcommand("Page", {Direction=direction})
				end
			end
			return true
		end
		screen:AddInputCallback(callback)
	end,
	OffCommand=function(self)
		self:stoptweening()
		Close(self)
		for _, box in ipairs(attached) do box:playcommand("Off") end
		context.CancelRequests()
	end
}

local leaderboard = Def.ActorFrame{
	Name="Leaderboard",
	InitCommand=function(self) self:visible(false) end,
	Def.Quad{ InitCommand=function(self) self:FullScreen():diffuse(0,0,0,0.875) end },
	Def.BitmapText{
		Font=context.Font, Text=THEME:GetString("Common", "PopupDismissText"),
		InitCommand=function(self) self:xy(_screen.cx, _screen.h-50):zoom(1.1):maxwidth((_screen.w-32)/1.1) end
	}
}
for _, player in ipairs(PlayerNumber) do
	local box = LoadActor(context.Path .. "Board.lua", {Player=player, Compact=false})
	leaderboard[#leaderboard+1] = box
end
af[#af+1] = leaderboard

return af

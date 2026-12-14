local context = SL.ArrowCloud.Module
local screen = SCREENMAN:GetTopScreen()
local gameplay = screen:GetName() == "ScreenGameplay"
local callback
local modalOpen = false
local attached = {}

local function Close(self)
	modalOpen = false
	self:GetChild("Leaderboard"):visible(false):playcommand("Off")
	if callback then screen:RemoveInputCallback(callback); callback=nil end
	if SCREENMAN:GetTopScreen() == screen then context.Redirect(false) end
end

local function AttachGameplay(self)
	for _, player in ipairs(GAMESTATE:GetHumanPlayers()) do
		local pn = ToEnumShortString(player)
		local original, parent = context.FindActor(context.GetActor(screen, "Underlay"), "ScoreBox" .. pn)
		if not parent then
			local pane = context.FindActor(context.GetActor(screen, "Underlay"), "StepStatsPane" .. pn)
			parent = context.GetActor(pane, "BannerAndData")
		end
		if parent and not context.GetActor(parent, pn .. "ArrowCloudScorebox") then
			context.Attachment = { Player=player, Original=original }
			parent:AddChildFromPath(context.Path .. "GameplayBox.lua")
			context.Attachment = nil
			local box = context.GetActor(parent, pn .. "ArrowCloudScorebox")
			if box then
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
		if gameplay then
			AttachGameplay(self)
		else
			self:GetChild("Scoreboxes"):playcommand("On")
		end
	end,
	OpenLeaderboardCommand=function(self)
		-- Let the sort menu finish restoring its own input first.
		self:sleep(0.05):queuecommand("ShowLeaderboard")
	end,
	ShowLeaderboardCommand=function(self)
		if modalOpen or SCREENMAN:GetTopScreen() ~= screen then return end
		modalOpen = true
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
		context.CancelRequests()
	end
}

local scoreboxes = Def.ActorFrame{Name="Scoreboxes"}
if not gameplay then
	for _, player in ipairs(PlayerNumber) do
		local box = LoadActor(context.Path .. "Board.lua", {Player=player, Compact=true})
		local init = box.InitCommand
		box.InitCommand=function(self)
			init(self)
			if GAMESTATE:GetNumSidesJoined() == 1 then
				self:xy(_screen.cx+80, _screen.cy+153)
			else
				self:zoom(0.65):xy(player == PLAYER_1 and _screen.cx-65 or _screen.w-57, _screen.cy+171)
			end
		end
		scoreboxes[#scoreboxes+1] = box
	end
end
af[#af+1] = scoreboxes

local leaderboard = Def.ActorFrame{
	Name="Leaderboard",
	InitCommand=function(self) self:visible(false) end,
	Def.Quad{ InitCommand=function(self) self:FullScreen():diffuse(0,0,0,0.875) end },
	Def.BitmapText{
		Font="Common Normal", Text="ARROW CLOUD LEADERBOARDS",
		InitCommand=function(self) self:xy(_screen.cx, 38):zoom(0.9):maxwidth((_screen.w-32)/0.9):maxheight(30/0.9) end
	},
	Def.BitmapText{
		Font="Common Normal", Text="Left / Right: ITG, EX, HardEX     Start / Select / Back: Close",
		InitCommand=function(self) self:xy(_screen.cx, _screen.h-30):zoom(0.65):maxwidth((_screen.w-32)/0.65) end
	}
}
for _, player in ipairs(PlayerNumber) do
	local box = LoadActor(context.Path .. "Board.lua", {Player=player, Compact=false})
	local init = box.InitCommand
	box.InitCommand=function(self)
		init(self)
		self:xy(GAMESTATE:GetNumSidesJoined() == 1 and _screen.cx or
			(_screen.cx+(player == PLAYER_1 and -1 or 1)*(_screen.w/4)), _screen.cy)
	end
	leaderboard[#leaderboard+1] = box
end
af[#af+1] = leaderboard

return af

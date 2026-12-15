local options = ...
local context = SL.ArrowCloud.Module
local player = options.Player
local pn = ToEnumShortString(player)
local compact = options.Compact
local evaluation = options.Evaluation
local gameplay = options.Gameplay
local count = compact and 7 or (evaluation and 10 or 15)
local font = context.Font
local rows = {}
local boards, index, pending = {}, 1, 0
local eventBoards = {}
local message = "Loading..."
local width, height, rowHeight, textZoom
local selfColor, rivalColor = color("#a1ff94"), color("#c29cff")
local typeColors = {
	ITG=SL.JudgmentColors["FA+"][2],
	EX=SL.JudgmentColors["FA+"][1],
	-- Base SL has no HardEX calculator or seventh judgment color; API scores still display.
	HardEX=type(CalculateHardExScore) == "function" and SL.JudgmentColors["FA+"][7] or color("#ff00cc")
}

local function Layout(self)
	if evaluation then
		-- Match the records panes: ten 22px rows at 0.8 zoom, without a boxed background.
		self:xy(0, _screen.cy-62)
		for i, row in ipairs(rows) do
			row.frame:y(i*22*0.8):visible(true)
			row.background:visible(false)
			row.rank:xy(-130*0.8, 0):halign(1):zoom(0.8):maxwidth(55)
			row.name:xy(-120*0.8, 0):halign(0):zoom(0.8):maxwidth(130)
			row.score:xy(16*0.8, 0):halign(0):zoom(0.8)
			row.date:xy(170*0.8, 0):halign(1):zoom(0.8)
		end
		self:GetChild("Type"):xy(-104, 0):halign(0):zoom(0.6):maxwidth(260/0.6)
		self:GetChild("LoadingSpinner"):xy(0, 80)
		return
	end
	local narrow = GetScreenAspectRatio() < 16/9 and GAMESTATE:GetNumSidesJoined() > 1
	width = compact and (narrow and not gameplay and 122 or 162) or (GAMESTATE:GetNumSidesJoined() == 1 and 330 or 230)
	height = compact and (not gameplay and context.HideGrooveStats and 94 or 80) or 360
	local board = boards[index]
	local isArrowCloud = not board or not board.GrooveStats
	local numRows = compact and (isArrowCloud and 7 or 5) or count
	rowHeight = compact and height/numRows or 20
	textZoom = compact and (isArrowCloud and (height == 94 and 0.8 or 0.75) or 0.87) or 0.75
	local border = compact and (height == 94 and 8 or 5) or 2
	self:GetChild("Outline"):zoomto(width+border, height+border)
	self:GetChild("Background"):zoomto(width, height)
	if not compact then
		self:GetChild("HeaderOutline"):y(-height/2+10):zoomto(width+2, 22)
		self:GetChild("HeaderBackground"):y(-height/2+10):zoomto(width, 20)
		self:GetChild("Header"):y(-height/2+10):maxwidth((width-100))
		self:GetChild("Type"):xy(width/2-4, -height/2+10)
		self:GetChild("PaneIcons"):y(height/2-10):maxwidth((width-16)/0.75)
	end
	for i, row in ipairs(rows) do
		local y = compact and (-height/2+rowHeight*(i-0.5)) or 20*(i-(count+1)/2)
		row.frame:y(y):visible(i <= numRows)
		row.background:zoomto(width, rowHeight)
		if compact then
			row.rank:x(-width/2+27):zoom(textZoom)
			row.name:x(-width/2+30):zoom(textZoom):maxwidth(narrow and not gameplay and 70 or 100)
			row.score:x(width/2-2):zoom(textZoom)
			if i == 1 then row.crown:x(-width/2+14):zoom(height == 94 and 0.08 or 0.075) end
		else
			row.rank:x(-width/2+30):zoom(textZoom):maxwidth(40)
			row.name:xy(-width/2+35, -3):halign(0):zoom(textZoom):maxwidth((width-115)/textZoom)
			row.score:xy(width/2-4, -3):zoom(textZoom):maxwidth(70/textZoom)
			row.date:xy(-width/2+35, 7):halign(0):zoom(0.4):maxwidth((width-45)/0.4)
		end
	end
	if compact and not gameplay then
		local shift = -(height-80)/2
		if GAMESTATE:GetNumSidesJoined() == 1 then
			self:zoom(1):xy(_screen.cx+80, pn == "P2" and _screen.cy*1.65-55+shift or _screen.cy+160+shift)
		else
			self:zoom(0.65):xy(pn == "P1" and (_screen.cx-(narrow and 48 or 65)) or
				(_screen.cx+(narrow and 279 or 371)), _screen.cy+178+shift)
		end
	elseif not compact then
		self:xy(GAMESTATE:GetNumSidesJoined() == 1 and _screen.cx or
			(_screen.cx+160*(player == PLAYER_1 and -1 or 1)), _screen.cy-15)
	end
end

local function Draw(self)
	Layout(self)
	local board = boards[index]
	local kind = board and board.type or "ITG"
	if evaluation then
		self:GetChild("Type"):settext(board and (board.Title or (kind == "HardEX" and "H.EX" or kind)) or "")
		for i, row in ipairs(rows) do
			local entry = board and board.scores[i]
			if type(entry) ~= "table" then entry = nil end
			local status = i == 1 and not entry
			local textColor = entry and (entry.isRival and color("#bd94ff") or (entry.isSelf and selfColor)) or Color.White
			row.rank:settext(entry and tostring(entry.rank or "---") .. "." or (i == 1 and "" or "---")):diffuse(textColor)
			row.name:settext(entry and tostring(entry.alias or entry.userAlias or "----") or
				(i == 1 and (board and (board.Message or "No Scores") or message) or "----")):diffuse(textColor)
			local score = entry and tonumber(entry.score)
			row.score:settext(entry and (not board.Event and score and string.format("%.2f%%", score) or tostring(entry.score or "------")) or (status and "" or "------"))
			row.score:diffuse(entry and entry.isFail and Color.Red or
				((kind == "EX" or kind == "HardEX") and typeColors[kind] or textColor))
			local year, month, day
			if entry and type(entry.date) == "string" then year, month, day = entry.date:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)") end
			local date = year and tonumber(month) >= 1 and tonumber(month) <= 12 and
				(THEME:GetString("HighScoreList", "Month" .. tonumber(month)) .. " " .. tonumber(day) .. ", " .. year) or "----------"
			row.date:settext(status and "" or date):diffuse(textColor)
		end
		self:GetChild("LoadingSpinner"):visible(pending > 0)
		return
	end
	local isArrowCloud = not board or not board.GrooveStats
	local scoreColor = compact and (typeColors[kind] or Color.White) or
		(kind == "HardEX" and color("#ff00cc") or (kind == "EX" and SL.JudgmentColors.ITG[1] or Color.White))
	self:GetChild("Outline"):diffuse(compact and (board and board.Color or typeColors[kind] or Color.White) or Color.White)
	self:GetChild("Type"):settext(isArrowCloud and (compact and kind == "HardEX" and "H.EX" or kind) or
		(board.Service == "GrooveStats" and kind == "EX" and "EX" or ""))
	if compact then
		self:GetChild("Type"):diffuse(scoreColor):diffusealpha(0.65)
		self:GetChild("ACLogo"):visible(isArrowCloud)
		self:GetChild("GSLogo"):visible(not isArrowCloud and board.Service == "GrooveStats")
		self:GetChild("ITLLogo"):visible(not isArrowCloud and board.Service == "ITL")
		self:GetChild("SRPGLogo"):visible(not isArrowCloud and board.Service == "RPG")
		for _, name in ipairs({"BoogieStats", "BoogieStatsEX"}) do
			local logo = self:GetChild(name .. "Logo")
			if logo then logo:visible(not isArrowCloud and board.Service == name) end
		end
	else
		self:GetChild("Header"):settext(board and board.Title or "Arrow Cloud")
		self:GetChild("PaneIcons"):visible(#boards > 1)
	end
	for i, row in ipairs(rows) do
		local entry = board and board.scores[i]
		if type(entry) ~= "table" then entry = nil end
		local highlighted = entry and (entry.isSelf or entry.isRival)
		local nameColor = entry and (entry.isSelf and selfColor or (entry.isRival and rivalColor)) or Color.White
		local background = entry and entry.isSelf and selfColor or color("#bd94ff")
		row.background:visible(not compact and highlighted == true):diffuse(background)
		local rank = entry and tostring(entry.rank or "") or ""
		row.rank:settext(rank ~= "" and rank.."." or ""):visible(not compact or i ~= 1)
		if row.crown then row.crown:visible(rank ~= ""):diffuse(nameColor) end
		row.name:settext(entry and tostring(entry.alias or entry.userAlias or "--") or
			(i == 1 and (board and (board.Message or "No Scores") or message) or ""))
		row.score:settext(entry and tostring(entry.score or "") or "")
		local textColor = compact and nameColor or (highlighted and Color.Black or Color.White)
		row.rank:diffuse(textColor)
		row.name:diffuse(textColor)
		if row.date then
			local date = entry and type(entry.date) == "string" and entry.date:match("^%d%d%d%d%-%d%d%-%d%d") or ""
			row.date:settext(date):diffuse(highlighted and Color.Black or color("#aaaaaa"))
		end
		if not compact then
			row.score:diffuse(highlighted and Color.Black or scoreColor)
		else
			row.score:diffuse(entry and entry.isFail and Color.Red or
				(kind == "EX" or kind == "HardEX") and scoreColor or nameColor)
		end
	end
	self:GetChild("LoadingSpinner"):visible(pending > 0)
end

-- Keep each service's boards in response order. The first available result appears immediately.
local function AppendBoards(self, result, error)
	for _, board in ipairs(result or {}) do
		boards[#boards+1] = board
		if compact and (board.type == "ITG" or board.type == "EX") and board.Service ~= "ITL" then
			local scoreKey = board.type == "EX" and "ExScore" or "Score"
			for _, entry in ipairs(board.scores) do
				local score = type(entry) == "table" and tonumber(entry.score)
				if score and not entry.isFail then
					if entry.isSelf or entry.isRival then SL[pn].Rival[scoreKey] = math.max(SL[pn].Rival[scoreKey], score) end
					if tonumber(entry.rank) == 1 then SL[pn].Rival["WR"..scoreKey] = math.max(SL[pn].Rival["WR"..scoreKey], score) end
				end
			end
		end
	end
	pending = math.max(0, pending-1)
	if error then message = error end
	if #boards == 0 and pending > 0 then return end
	Draw(self)
	if (compact or evaluation) and not self.rotating and #boards > 0 then
		self.rotating = true
		self:sleep(5):queuecommand("Rotate")
	end
end

local function GrooveStatsBoards(response)
	if response.error or response.statusCode ~= 200 then return {}, "Failed to Load" end
	local ok, data = pcall(JsonDecode, response.body)
	local scores = ok and type(data) == "table" and data[player == PLAYER_1 and "player1" or "player2"]
	if type(scores) ~= "table" or scores.chartHash ~= SL[pn].Streams.Hash then return {} end
	local result = {}
	local mods = SL[pn].ActiveModifiers
	local song = GAMESTATE:GetCurrentSong()
	local group = song and song:GetGroupName():lower() or ""
	local service = response.headers and response.headers["bs-leaderboard-player-" .. (player == PLAYER_1 and "1" or "2")]
	local gsService = service == "BS" and "BoogieStats" or (service == "BS-EX" and "BoogieStatsEX" or "GrooveStats")
	if not FILEMAN:DoesFileExist(THEME:GetCurrentThemeDirectory() .. "Graphics/" .. gsService .. ".png") then gsService = "GrooveStats" end
	local gsColor = gsService == "GrooveStats" and color("#007b85") or color("#8000ff")
	local function Add(entries, kind, service, borderColor)
		if type(entries) ~= "table" then return end
		local board = {type=kind, scores={}, GrooveStats=true, Service=service, Color=borderColor}
		local names = {}
		for _, entry in ipairs(entries) do
			if type(entry) == "table" and entry.name and not names[entry.name] then
				names[entry.name] = true
				board.scores[#board.scores+1] = {
					rank=entry.rank, alias=entry.name, score=string.format("%.2f", (tonumber(entry.score) or 0)/100),
					isSelf=entry.isSelf, isRival=entry.isRival, isFail=entry.isFail
				}
				if service == "ITL" and entry.isSelf and type(UpdateItlExScore) == "function" then
					UpdateItlExScore(player, SL[pn].Streams.Hash, entry.score)
				end
				if #board.scores == 5 then break end
			end
		end
		result[#result+1] = board
	end
	if not context.HideGrooveStats then
		local function ITG() if mods.SBITGScore ~= false then Add(scores.gsLeaderboard, service == "BS-EX" and "EX" or "ITG", gsService, gsColor) end end
		local function EX() if mods.SBExScore ~= false then Add(scores.exLeaderboard, "EX", gsService, gsColor) end end
		if mods.ShowExScore then EX(); ITG() else ITG(); EX() end
	end
	if mods.SBEvents ~= false then
		if scores.rpg and (not context.HideGrooveStats or group:find("stamina rpg", 1, true)) then
			Add(scores.rpg.rpgLeaderboard, "RPG", "RPG", color("1,0.972,0.792,1"))
		end
		if scores.itl and (not context.HideGrooveStats or group:find("itl online", 1, true)) then
			Add(scores.itl.itlLeaderboard, "EX", "ITL", color("1,0.2,0.406,1"))
		end
	end
	return result
end

local function Cancel(self)
	self.generation = (self.generation or 0)+1
	self:stoptweening()
	self:GetChild("Content"):stoptweening():diffusealpha(1)
	self.rotating = false
	if self.request then
		local request = self.request
		self.request = nil
		context.Requests[request] = nil
		request:Cancel()
	end
	local requestActor = self:GetChild("GrooveStatsRequest")
	if requestActor then requestActor:playcommand("Cancel") end
end

local function ChartChanged(self)
	if not self.active or not compact or gameplay then return end
	self:playcommand("Refresh")
end

local af = Def.ActorFrame{
	Name=pn .. (compact and "ArrowCloudScorebox" or "ArrowCloudLeaderboard"),
	InitCommand=function(self) self:visible(false); self.active=false end,
	OnCommand=function(self)
		self.active=true
		self.screen=SCREENMAN:GetTopScreen()
		self:playcommand("Refresh")
	end,
	OffCommand=function(self)
		self.active=false
		Cancel(self)
	end,
	RefreshCommand=function(self)
		if not self.active or SCREENMAN:GetTopScreen() ~= self.screen then return end
		Cancel(self)
		local visible = GAMESTATE:IsHumanPlayer(player) and GAMESTATE:GetCurrentSong() ~= nil and
			GAMESTATE:GetCurrentSteps(player) ~= nil and (gameplay or not GAMESTATE:IsCourseMode())
		if gameplay and not SL[pn].ActiveModifiers.DisplayScorebox then visible = false end
		self:visible(visible)
		if not visible then return end
		context.RefreshProfiles()
		boards, index, pending, message = {}, 1, 0, "Loading..."
		if compact then SL[pn].Rival = {Score=0, ExScore=0, WRScore=0, WRExScore=0} end
		Draw(self)
		self:GetChild("LoadingSpinner"):visible(true)
		self:sleep(0.2):queuecommand("Request")
	end,
	RequestCommand=function(self)
		if not self.active or SCREENMAN:GetTopScreen() ~= self.screen then return end
		-- The theme debounces hashing while the wheel moves. Never send the previous chart's hash.
		if not gameplay and not context.ChartReady(player) then
			self:sleep(0.2):queuecommand("Request")
			return
		end
		local generation = self.generation
		local function Receive(result, error)
			if not self.active or generation ~= self.generation or SCREENMAN:GetTopScreen() ~= self.screen then return end
			AppendBoards(self, result, error)
		end
		local song = GAMESTATE:GetCurrentSong()
		local group = song and song:GetGroupName():lower() or ""
		local gs = compact and IsServiceAllowed(SL.GrooveStats.GetScores) and
			SL[pn].ApiKey ~= "" and SL[pn].Streams.Hash ~= "" and
			(not context.HideGrooveStats or group:find("itl online", 1, true) or group:find("stamina rpg", 1, true))
		pending = gs and 2 or 1
		self.request = context.RequestBoards(self.screen, player, count, function(result, error)
			if not self.active or generation ~= self.generation or SCREENMAN:GetTopScreen() ~= self.screen then return end
			self.request = nil
			if compact and (not result or #result == 0) then
				result = {}
				result[1] = {type="ITG", scores={}, Message=error or "No Scores Yet"}
			end
			if evaluation then
				local combined = {}
				for _, board in ipairs(result or {}) do combined[#combined+1] = board end
				for _, board in ipairs(eventBoards) do combined[#combined+1] = board end
				result = combined
			end
			Receive(result, error)
		end)
		if gs then
			local n = player == PLAYER_1 and "1" or "2"
			local query = {maxLeaderboardResults=5}
			query["chartHashP"..n] = SL[pn].Streams.Hash
			local requestActor = self:GetChild("GrooveStatsRequest")
			requestActor.leaving_screen = false
			requestActor:playcommand("MakeGrooveStatsRequest", {
				endpoint="?action=playerLeaderboards&"..NETWORK:EncodeQueryParameters(query),
				method="GET", headers={["x-api-key-player-"..n]=SL[pn].ApiKey}, timeout=10,
				callback=function(response)
					if not self.active or generation ~= self.generation or SCREENMAN:GetTopScreen() ~= self.screen then return end
					Receive(GrooveStatsBoards(response))
				end
			})
			requestActor:GetChild("Spinner"):visible(false)
		end
	end,
	RotateCommand=function(self)
		if not self.active or #boards == 0 then return end
		index = index % #boards+1
		self:GetChild("Content"):linear(0.25):diffusealpha(0)
		self:sleep(0.25):queuecommand("DrawBoard"):sleep(4.75):queuecommand("Rotate")
	end,
	DrawBoardCommand=function(self)
		Draw(self)
		self:GetChild("Content"):linear(0.25):diffusealpha(1)
	end,
	PageCommand=function(self, params)
		if #boards == 0 then return end
		index = (index-1+params.Direction) % #boards+1
		Draw(self)
	end,
	ArrowCloudSettingsChangedMessageCommand=ChartChanged,
	ArrowCloudSubmitResultMessageCommand=function(self, params)
		if evaluation and self.active and params and params.ok and params.player == pn and SCREENMAN:GetTopScreen() == self.screen then
			eventBoards = {}
			for _, page in ipairs(context.EventPages(params.responseData)) do
				if #page.Entries > 0 then
					eventBoards[#eventBoards+1] = {Title=page.Name, type=page.Type, scores=page.Entries, Event=true}
				end
			end
			-- Read the leaderboard again after the submitted score has been processed.
			context.Cache = {}
			self:playcommand("Refresh")
		end
	end,
	ChartParsedMessageCommand=ChartChanged,
	P1ChartParsedMessageCommand=function(self) if player == PLAYER_1 then ChartChanged(self) end end,
	P2ChartParsedMessageCommand=function(self) if player == PLAYER_2 then ChartChanged(self) end end,
	PlayerProfileSetMessageCommand=ChartChanged,
	PlayerJoinedMessageCommand=ChartChanged,
	PlayerUnjoinedMessageCommand=ChartChanged,
	CurrentSongChangedMessageCommand=ChartChanged,
	CurrentStepsP1ChangedMessageCommand=function(self) if player == PLAYER_1 then ChartChanged(self) end end,
	CurrentStepsP2ChangedMessageCommand=function(self) if player == PLAYER_2 then ChartChanged(self) end end,
}

if not evaluation then
	af[#af+1] = Def.Quad{Name="Outline"}
	af[#af+1] = Def.Quad{Name="Background", InitCommand=function(self) self:diffuse(Color.Black) end}
else
	af[#af+1] = Def.Sprite{
		Name="ACLogo", Texture=context.Path .. "Assets/logo.png",
		InitCommand=function(self) self:y(80):zoom(0.22):diffusealpha(0.5) end
	}
end

if compact then
	af[#af+1] = Def.Sprite{
		Name="ACLogo", Texture=context.Path .. "Assets/logo.png",
		InitCommand=function(self) self:zoom(0.08):diffusealpha(0.25) end
	}
	for _, logo in ipairs({
		{"GSLogo", "GrooveStats.png", 0.8, 0.5},
		{"ITLLogo", "ITL.png", 0.45, 0.2},
		{"SRPGLogo", "_VisualStyles/SRPG10/logo_alt (doubleres).png", 0.07, 0.4}
	}) do
		af[#af+1] = Def.Sprite{
			Name=logo[1], Texture=THEME:GetPathG("", logo[2]),
			InitCommand=function(self) self:zoom(logo[3]):diffusealpha(logo[4]):visible(false) end
		}
	end
	for _, name in ipairs({"BoogieStats", "BoogieStatsEX"}) do
		local texture = THEME:GetCurrentThemeDirectory() .. "Graphics/" .. name .. ".png"
		if FILEMAN:DoesFileExist(texture) then
			af[#af+1] = Def.Sprite{Name=name .. "Logo", Texture="/" .. texture:gsub("^/+", ""),
				InitCommand=function(self) self:zoom(0.8):diffusealpha(0.5):visible(false) end}
		end
	end
	local requestActor = RequestResponseActor(0, 0)
	requestActor.Name = "GrooveStatsRequest"
	af[#af+1] = requestActor
elseif not evaluation then
	af[#af+1] = Def.Quad{Name="HeaderOutline"}
	af[#af+1] = Def.Quad{Name="HeaderBackground", InitCommand=function(self) self:diffuse(color("#2a6099")) end}
	af[#af+1] = Def.BitmapText{Name="Header", Font=font, Text="Arrow Cloud"}
	af[#af+1] = Def.BitmapText{Name="PaneIcons", Font=font,
		Text="&MENULEFT;  More Leaderboards  &MENURIGHT;",
		InitCommand=function(self) self:zoom(0.75) end}
end
af[#af+1] = Def.BitmapText{
	Name="Type", Font=font,
	InitCommand=function(self) self:zoom(compact and 1 or 0.7); if not compact then self:halign(1) end end
}

local content = Def.ActorFrame{Name="Content"}
for i=1,count do
	local row = {}
	rows[i] = row
	local frame = Def.ActorFrame{
		InitCommand=function(self) row.frame=self end,
		Def.Quad{InitCommand=function(self) row.background=self; self:visible(false) end},
		Def.BitmapText{
			Font=font,
			InitCommand=function(self) row.rank=self; self:halign(1) end
		},
		Def.BitmapText{
			Font=font,
			InitCommand=function(self) row.name=self; self:halign(compact and 0 or 0.5) end
		},
		Def.BitmapText{
			Font=font,
			InitCommand=function(self) row.score=self; self:halign(1) end
		}
	}
	if compact and i == 1 then
		frame[#frame+1] = Def.Sprite{Texture=THEME:GetPathG("", "crown.png"),
			InitCommand=function(self) row.crown=self end}
	end
	if not compact then
		frame[#frame+1] = Def.BitmapText{Font=font, InitCommand=function(self) row.date=self end}
	end
	content[#content+1] = frame
end
af[#af+1] = content
af[#af+1] = Def.Sprite{
	Name="LoadingSpinner", Texture=THEME:GetPathG("", "LoadingSpinner 10x3.png"),
	Frames=Sprite.LinearFrames(30, 1),
	InitCommand=function(self) self:zoom(0.15):diffuse(GetHexColor(SL.Global.ActiveColorIndex, true)):visible(false) end
}
return af

local options = ...
local context = SL.ArrowCloud.Module
local player = options.Player
local pn = ToEnumShortString(player)
local compact = options.Compact
local count = compact and 7 or 15
local width = compact and 162 or (GAMESTATE:GetNumSidesJoined() == 1 and 330 or 250)
local rowHeight = compact and 12 or 20
local height = count*rowHeight+24
local headerZoom = compact and 0.6 or 0.8
local typeWidth = compact and 42 or 70
local titleWidth = width-22-typeWidth-12
local rows = {}
local boards, index, message = {}, 1, "Loading..."

local function Draw(self)
	local board = boards[index]
	local kind = board and board.type or ""
	local scoreColor = kind == "HardEX" and color("#ff00cc") or (kind == "EX" and color("#21CCE8") or Color.White)
	self:GetChild("Type"):settext(kind)
	for i, row in ipairs(rows) do
		local entry = board and board.scores[i]
		if type(entry) ~= "table" then entry = nil end
		local highlighted = entry and (entry.isSelf or entry.isRival)
		row.background:visible(highlighted == true)
		row.background:diffuse(entry and entry.isRival and color("#ffd65c") or Color.White)
		row.rank:settext(entry and tostring(entry.rank or "") or "")
		row.name:settext(entry and tostring(entry.alias or entry.userAlias or "--") or (i == 1 and (message or "No Scores Yet") or ""))
		row.score:settext(entry and tostring(entry.score or "") or "")
		row.rank:diffuse(highlighted and Color.Black or Color.White)
		row.name:diffuse(highlighted and Color.Black or Color.White)
		row.score:diffuse(highlighted and Color.Black or scoreColor)
	end
end

local af = Def.ActorFrame{
	Name=pn .. (compact and "ArrowCloudScorebox" or "ArrowCloudLeaderboard"),
	InitCommand=function(self) self:visible(false); self.active=false end,
	OnCommand=function(self)
		self.active=true
		self.screen=SCREENMAN:GetTopScreen()
		self:queuecommand("Refresh")
	end,
	OffCommand=function(self)
		self.active=false
		self:stoptweening()
		if self.original then self.original:visible(self.originalVisible) end
	end,
	RefreshCommand=function(self)
		if not self.active or SCREENMAN:GetTopScreen() ~= self.screen then return end
		self:stoptweening()
		self:visible(GAMESTATE:IsHumanPlayer(player))
		if not GAMESTATE:IsHumanPlayer(player) then return end
		if compact and not SL[pn].ActiveModifiers.DisplayScorebox then self:visible(false); return end
		context.RefreshProfiles()
		boards, index, message = {}, 1, "Loading..."
		Draw(self)
		self:sleep(0.2):queuecommand("Request")
	end,
	RequestCommand=function(self)
		context.RequestBoards(self.screen, player, count, function(result, error)
			if not self.active or SCREENMAN:GetTopScreen() ~= self.screen then return end
			boards, index, message = result or {}, 1, error
			Draw(self)
			if compact then self:queuecommand("Rotate") end
		end)
	end,
	RotateCommand=function(self)
		if not self.active then return end
		local includeOriginal = self.original and not context.HideGrooveStats
		local boardCount = math.max(1, #boards)
		local showingOriginal = includeOriginal and index > boardCount
		self:visible(not showingOriginal)
		if self.original then self.original:visible(showingOriginal and self.originalVisible) end
		if not showingOriginal then Draw(self) end
		local total = boardCount + (includeOriginal and 1 or 0)
		index = index % total + 1
		self:sleep(5):queuecommand("Rotate")
	end,
	PageCommand=function(self, params)
		if #boards == 0 then return end
		index = (index-1+params.Direction) % #boards+1
		Draw(self)
	end,
	ArrowCloudSettingsChangedMessageCommand=function(self) self:queuecommand("Refresh") end,
	ChartParsedMessageCommand=function(self) if self.active and compact then self:queuecommand("Refresh") end end,
	P1ChartParsedMessageCommand=function(self) if self.active and compact and player == PLAYER_1 then self:queuecommand("Refresh") end end,
	P2ChartParsedMessageCommand=function(self) if self.active and compact and player == PLAYER_2 then self:queuecommand("Refresh") end end,
	PlayerJoinedMessageCommand=function(self) if self.active then self:queuecommand("Refresh") end end,
	PlayerUnjoinedMessageCommand=function(self) if self.active then self:queuecommand("Refresh") end end,
	CurrentSongChangedMessageCommand=function(self) if self.active and compact then self:queuecommand("Refresh") end end,
	CurrentStepsP1ChangedMessageCommand=function(self) if self.active and compact and player == PLAYER_1 then self:queuecommand("Refresh") end end,
	CurrentStepsP2ChangedMessageCommand=function(self) if self.active and compact and player == PLAYER_2 then self:queuecommand("Refresh") end end,
	Def.Quad{ InitCommand=function(self) self:zoomto(width+4, height+4):diffuse(Color.White) end },
	Def.Quad{ InitCommand=function(self) self:zoomto(width, height):diffuse(Color.Black) end },
	Def.Quad{ InitCommand=function(self) self:y(-height/2+9):zoomto(width, 18):diffuse(color("#2a6099")) end },
	Def.Sprite{
		Texture=context.Path .. "Assets/logo.png",
		InitCommand=function(self) self:xy(-width/2+10, -height/2+9):zoomto(14, 14) end
	},
	Def.BitmapText{
		Font="Common Normal", Text="Arrow Cloud",
		InitCommand=function(self)
			self:xy(-width/2+22, -height/2+9):halign(0):zoom(headerZoom)
				:maxwidth(titleWidth/headerZoom):maxheight(14/headerZoom)
		end
	},
	Def.BitmapText{
		Name="Type", Font="Common Normal",
		InitCommand=function(self)
			self:xy(width/2-5, -height/2+9):halign(1):zoom(headerZoom)
				:maxwidth(typeWidth/headerZoom):maxheight(14/headerZoom)
		end
	}
}

for i=1,count do
	local row = {}
	rows[i] = row
	af[#af+1] = Def.ActorFrame{
		InitCommand=function(self) self:y(-height/2+24+(i-1)*rowHeight) end,
		Def.Quad{ InitCommand=function(self) row.background=self; self:zoomto(width-4, rowHeight-1):visible(false) end },
		Def.BitmapText{
			Font="Common Normal",
			InitCommand=function(self) row.rank=self; self:x(-width/2+4):halign(0):zoom(compact and 0.5 or 0.65):maxwidth(38) end
		},
		Def.BitmapText{
			Font="Common Normal",
			InitCommand=function(self) row.name=self; self:x(-width/2+(compact and 23 or 38)):halign(0):zoom(compact and 0.5 or 0.65):maxwidth((width-(compact and 78 or 125))/(compact and 0.5 or 0.65)) end
		},
		Def.BitmapText{
			Font="Common Normal",
			InitCommand=function(self) row.score=self; self:x(width/2-4):halign(1):zoom(compact and 0.5 or 0.65):maxwidth((compact and 48 or 80)/(compact and 0.5 or 0.65)) end
		}
	}
end

return af

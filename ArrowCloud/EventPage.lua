local rows = {}
local af = Def.ActorFrame{
	Name="EventPage",
	InitCommand=function(self) self:visible(false) end,
	SetPageCommand=function(self, params)
		local page = params.Page
		self:GetChild("Title"):settext(page.Name)
		self:GetChild("Type"):settext(page.Type)
		self:GetChild("Messages"):settext(table.concat(page.Messages, "\n"))
		for i, row in ipairs(rows) do
			local entry = page.Entries[i]
			if type(entry) ~= "table" then entry = nil end
			local highlighted = entry and (entry.isSelf or entry.isRival)
			row.background:visible(highlighted == true):diffuse(entry and entry.isSelf and color("#a1ff94") or color("#bd94ff"))
			local textColor = highlighted and Color.Black or Color.White
			row.rank:settext(entry and tostring(entry.rank or "").."." or ""):diffuse(textColor)
			row.name:settext(entry and tostring(entry.userAlias or entry.alias or "--") or ""):diffuse(textColor)
			row.score:settext(entry and tostring(entry.score or "") or ""):diffuse(textColor)
			local delta = entry and tonumber(entry.delta)
			row.delta:settext(delta and delta ~= 0 and string.format("%+g", delta) or ""):diffuse(textColor)
		end
	end,
	Def.Quad{InitCommand=function(self) self:y(-158):zoomto(320, 24):diffuse(color("#2a6099")) end},
	Def.BitmapText{Name="Title", Font="Common Normal", InitCommand=function(self) self:y(-158):zoom(0.8):maxwidth(300/0.8) end},
	Def.BitmapText{Name="Type", Font="Common Normal", InitCommand=function(self) self:y(-133):zoom(0.7):maxwidth(300/0.7) end},
	Def.BitmapText{Name="Messages", Font="Common Normal", InitCommand=function(self)
		self:xy(-150, -115):halign(0):valign(0):zoom(0.65):wrapwidthpixels(300/0.65):maxheight(62/0.65)
	end}
}
for i=1,10 do
	local row = {}
	rows[i] = row
	af[#af+1] = Def.ActorFrame{
		InitCommand=function(self) self:y(-38+(i-1)*19) end,
		Def.Quad{InitCommand=function(self) row.background=self; self:zoomto(312,19):visible(false) end},
		Def.BitmapText{Font="Common Normal", InitCommand=function(self) row.rank=self; self:x(-148):halign(0):zoom(0.65):maxwidth(25/0.65) end},
		Def.BitmapText{Font="Common Normal", InitCommand=function(self) row.name=self; self:x(-122):halign(0):zoom(0.7):maxwidth(165/0.7) end},
		Def.BitmapText{Font="Common Normal", InitCommand=function(self) row.score=self; self:x(114):halign(1):zoom(0.7):maxwidth(65/0.7) end},
		Def.BitmapText{Font="Common Normal", InitCommand=function(self) row.delta=self; self:x(150):halign(1):zoom(0.55):maxwidth(32/0.55) end}
	}
end
return af

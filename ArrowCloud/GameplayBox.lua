local context = SL.ArrowCloud.Module
local attachment = context.Attachment
local player, original = attachment.Player, attachment.Original
local box = LoadActor(context.Path .. "Board.lua", {Player=player, Compact=true})
local init = box.InitCommand
box.InitCommand=function(self)
	init(self)
	self.original = original
	self.originalVisible = original and original:GetVisible() or false
	if original then
		self:xy(original:GetX(), original:GetY()):zoomx(original:GetZoomX()):zoomy(original:GetZoomY())
	else
		local style = GAMESTATE:GetCurrentStyle():GetName()
		self:xy(style == "double" and GetNotefieldWidth()-140 or
			70*(player == PLAYER_1 and 1 or -1), -115)
	end
end
return box

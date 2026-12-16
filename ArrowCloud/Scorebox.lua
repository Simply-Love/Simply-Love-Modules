local context = SL.ArrowCloud.Module
local attachment = context.Attachment
local player, original = attachment.Player, attachment.Original
local box = LoadActor(context.Path .. "Board.lua", {Player=player, Compact=true, Gameplay=attachment.Gameplay})
local init = box.InitCommand
box.InitCommand=function(self)
	init(self)
	if original then
		self:xy(original:GetX(), original:GetY()):zoomx(original:GetZoomX()):zoomy(original:GetZoomY())
	elseif attachment.Gameplay then
		local style = GAMESTATE:GetCurrentStyle():GetName()
		self:xy(style == "double" and GetNotefieldWidth()-140 or
			70*(player == PLAYER_1 and 1 or -1), -115)
		if style ~= "double" then
			if GetNotefieldX(player) == _screen.cx and IsUsingWideScreen() then self:addx(2*(player == PLAYER_1 and 1 or -1)) end
			if GetScreenAspectRatio() > 21/9 and GAMESTATE:GetNumSidesJoined() > 1 then self:x(-self:GetX()) end
		end
	end
end
return box

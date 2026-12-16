local t = {}

t.ModuleInfo = {
	Name = "Unsupported Module Shop",
	Description = "Adds unvetted modules to the module browser. These modules are unsupported; install them at your own risk.",
	Author = "Crash Cringle",
	Version = "1.0.0",
	Updated = "2026-12-15",
	-- I'll change the host later for the module stuff when everything's up. Just for sake of POC it's using this.
	RequiredHosts = { "api.github.com", "raw.githubusercontent.com" },
	Requirements = { Game = "ITGmania" },
}

t.ScreenSelectModule = Def.Actor{
	ModuleProvidersMessageCommand=function(self, params)
		params.Providers[#params.Providers+1] = LoadActor(
			THEME:GetPathB("ScreenSelectModule", "overlay/GitHub.lua"),
			{ Repository="CrashCringle12/Simply-Love-Modules", Branch="unsupported" })
	end,
}

return t

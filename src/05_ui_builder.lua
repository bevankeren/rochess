-- ============================================================================
-- 5. BEVERLYLIB INTERFACE
-- House style: BeverlyLIB 326e5a3, Side layout, 172px sidebar, 740x540, r=10,
-- Dusty Rose palette. Every option ID and callback is unchanged from the
-- original layout so the engine wiring in 06 keeps working verbatim.
-- ============================================================================

-- Shared overlay accent, mirrored from the Dusty Rose house palette
local THEME = {
	Accent = Color3.fromRGB(232, 121, 155),
	Gold = Color3.fromRGB(245, 196, 81),
	Amber = Color3.fromRGB(235, 168, 76),
}

-- Tries the immutable pin first, then the branch; rejects 404 bodies
local function loadRemoteLua(path)
	local attempts = { LIB_BASE .. path, LIB_REPO .. path }
	for _, url in ipairs(attempts) do
		for _ = 1, 2 do
			local ok, src = pcall(function() return game:HttpGet(url) end)
			if ok and type(src) == "string" and #src > 50 and not string.find(src, "^404:") then
				local fn = loadstring(src)
				if type(fn) == "function" then
					local okRun, mod = pcall(fn)
					if okRun and type(mod) == "table" then
						return mod
					end
				end
			end
			task.wait(0.25)
		end
	end
	return nil, "Failed to download " .. path
end

local Library, libErr = loadRemoteLua("Library.lua")
if not Library then
	pcall(function() overlayGui:Destroy() end)
	if arrowHeadImageObj then
		pcall(function() arrowHeadImageObj:Destroy() end)
	end
	error("[BeverlyHub] Failed to load BeverlyLIB: " .. tostring(libErr))
end
local ThemeManager = loadRemoteLua("addons/ThemeManager.lua")
local SaveManager = loadRemoteLua("addons/SaveManager.lua")

local Options = Library.Options
local Toggles = Library.Toggles

-- Brand logo: validated PNG byte count + magic header before getcustomasset
local function resolveBrandLogo()
	if ClientCtx.__brandLogoResolved then
		return ClientCtx.__brandLogo
	end
	ClientCtx.__brandLogoResolved = true
	local LOGO_PNG = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAXklEQVR42u3XuQ0AIBADwWubWmiQLkwJ6D4wkoMNkSYCY2tMe5kJEDiEQ20AOCsDIFkKgKJCABTnAqCpPwBojhuASwkggAC8AN2Eeg1pBgnFJKMYpRSznOZjor9hSxuR9Ap7KMMX7QAAAABJRU5ErkJggg=="
	local LOGO_BYTES = 151
	local decode = rawget(_G, "base64_decode") or rawget(_G, "Base64Decode")
	local assetFn = rawget(_G, "getcustomasset") or rawget(_G, "getsynasset")
	if type(decode) ~= "function" or type(assetFn) ~= "function" or type(writefile) ~= "function" then
		return nil
	end
	local ok, data = pcall(decode, LOGO_PNG)
	if not ok or type(data) ~= "string" or #data ~= LOGO_BYTES or data:sub(1, 8) ~= "\137PNG\r\n\26\n" then
		warn("[RoChess] brand logo failed validation")
		return nil
	end
	if type(isfolder) == "function" and type(makefolder) == "function" and not isfolder("Fluffy") then
		pcall(makefolder, "Fluffy")
	end
	local path = "Fluffy/logo_" .. LOGO_BYTES .. ".png"
	pcall(writefile, path, data)
	local okAsset, asset = pcall(assetFn, path)
	if okAsset and type(asset) == "string" then
		ClientCtx.__brandLogo = asset
		return asset
	end
	return nil
end

local Window = Library:CreateWindow({
	Title                  = "Fluffy",
	Version                = "RoChess",
	Icon                   = resolveBrandLogo(),
	IconSize               = UDim2.fromOffset(22, 22),
	Badge                  = "v" .. HUB_VERSION,
	TabLayout              = "Side",
	SideTabsWidth          = 172,
	Size                   = UDim2.fromOffset(740, 540),
	CornerRadius           = 10,
	IconRail               = false,
	ExpandIconRail         = false,
	ModuleAccents          = false,
	AdaptiveColumns        = true,
	ShowProfile            = true,
	Username               = true,
	ScriptStatus           = true,
	ScriptHeartbeatTimeout = 12,
	GlobalSearch           = true,
	Footer                 = "",
	FooterLeft             = "Fluffy · RoChess",
	FooterRight            = "v" .. HUB_VERSION,
	Center                 = true,
	AutoShow               = true,
	Resizable              = true,
	NotifySide             = "Right",
	ToggleKeybind          = Enum.KeyCode.RightShift,
	Animations             = {
		ToggleWindow = true,
		TabSwitch    = true,
		Groupbox     = true,
		Dropdown     = true,
		KeyPicker    = true,
		ScriptPulse  = false,
	},
})
ClientCtx.Window = Window
if Library.ScreenGui then
	pcall(function() Library.ScreenGui:SetAttribute("FluffyOwner", "RoChess") end)
end
if Library.OverlayScreenGui then
	pcall(function() Library.OverlayScreenGui:SetAttribute("FluffyOwner", "RoChess") end)
end
if type(Window.SetProfile) == "function" then
	pcall(Window.SetProfile, Window, { Name = LocalPlayer.DisplayName, Game = "RoChess" })
end
pcall(function() Window:SetScriptStatus("Idle", "RoChess") end)

local catMain  = Window:AddCategory({ Name = "Main",  Order = 1 })
local catOther = Window:AddCategory({ Name = "Other", Order = 2 })

Window:AddHomeTemplate({
	Name     = "Home",
	Icon     = "home",
	Order    = 0,
	Category = catMain,
	Version  = "v" .. HUB_VERSION,
	Edition  = "Premium",
	Stats    = false,
	Changes  = {
		"Dusty Rose warm velvet redesign",
		"Sidebar modules: Engine, Auto-Farm, Settings",
		"Same engine core, same option ids",
	},
})

local Tabs = {
	Main = catMain:AddTab({ Name = "Engine", Icon = "cpu" }),
	Farm = catMain:AddTab({ Name = "Auto-Farm", Icon = "trending-up" }),
	Settings = catOther:AddTab({ Name = "Settings", Icon = "settings" }),
}

local triggerRecalc -- forward declaration
local performSafeAutoMove -- forward declaration
local cleanup -- forward declaration

local recalcQueued = false
local function scheduleRecalc()
	if recalcQueued then
		return
	end
	recalcQueued = true
	task.defer(function()
		recalcQueued = false
		if ClientCtx.Alive and ClientCtx.App and triggerRecalc then
			triggerRecalc(true)
		end
	end)
end

local function hasLayer(map, name)
	if type(map) ~= "table" then
		return false
	end
	if map[name] == true then
		return true
	end
	for _, v in ipairs(map) do
		if v == name then
			return true
		end
	end
	return false
end

local function syncConfigFromUI()
	CONFIG.Enabled = (Toggles.BoardAssist == nil) or (Toggles.BoardAssist.Value == true)
	local layers = Options.VisualLayers and Options.VisualLayers.Value
	if type(layers) == "table" then
		CONFIG.ShowArrows = hasLayer(layers, "Best Move Arrow")
		CONFIG.ShowPonder = hasLayer(layers, "Opponent Ponder")
		CONFIG.ShowHighlights = hasLayer(layers, "Square Highlights")
		CONFIG.ShowEvalBar = hasLayer(layers, "Eval Bar")
		CONFIG.ShowEngineBadge = hasLayer(layers, "Engine Badge")
		CONFIG.DynamicModeColors = hasLayer(layers, "Dynamic Mode Colors")
	end
	if Options.ArrowColor and typeof(Options.ArrowColor.Value) == "Color3" then
		CONFIG.ArrowColor = Options.ArrowColor.Value
	end
	if Options.EngineMode and type(Options.EngineMode.Value) == "string" then
		CONFIG.EngineMode = Options.EngineMode.Value
	end
	if Options.PlayStyle and type(Options.PlayStyle.Value) == "string" then
		CONFIG.PlayStyle = Options.PlayStyle.Value
	end
	CONFIG.AutoAdapt = (Toggles.AutoAdapt == nil) or (Toggles.AutoAdapt.Value == true)
	if Options.StockfishDepth and tonumber(Options.StockfishDepth.Value) then
		CONFIG.StockfishDepth = math.clamp(math.floor(tonumber(Options.StockfishDepth.Value)), 8, 18)
	end
	if Options.LuauMaxPly and tonumber(Options.LuauMaxPly.Value) then
		CONFIG.LuauMaxDepth = math.clamp(math.floor(tonumber(Options.LuauMaxPly.Value)), 3, 30)
	end
	if Options.VpsApiUrl and type(Options.VpsApiUrl.Value) == "string" then
		CONFIG.VpsApiUrl = string.gsub(Options.VpsApiUrl.Value, "^%s*(.-)%s*$", "%1")
	end
	if Options.LocalWsUrl and type(Options.LocalWsUrl.Value) == "string" and Options.LocalWsUrl.Value ~= "" then
		CONFIG.LocalWsUrl = Options.LocalWsUrl.Value
	end
	CONFIG.OnlyMyTurn = (Toggles.OnlyMyTurn == nil) or (Toggles.OnlyMyTurn.Value == true)
	CONFIG.AntiEngineTurbo = (Toggles.AntiEngineTurbo == nil) or (Toggles.AntiEngineTurbo.Value == true)
	CONFIG.PauseTurboOnSpectate = (Toggles.PauseTurboOnSpectate == nil) or (Toggles.PauseTurboOnSpectate.Value == true)
	CONFIG.AutoPlay = (Toggles.AutoPlay ~= nil) and (Toggles.AutoPlay.Value == true)
	CONFIG.AutoNextPuzzle = (Toggles.AutoNextPuzzle ~= nil) and (Toggles.AutoNextPuzzle.Value == true)
	if Options.AutoDelayMin and tonumber(Options.AutoDelayMin.Value) then
		CONFIG.AutoDelayMin = math.clamp(tonumber(Options.AutoDelayMin.Value), 0.2, 5.0)
	end
	if Options.AutoDelayMax and tonumber(Options.AutoDelayMax.Value) then
		CONFIG.AutoDelayMax = math.clamp(tonumber(Options.AutoDelayMax.Value), 0.5, 10.0)
	end
	CONFIG.SmartDelay = (Toggles.SmartDelay == nil) or (Toggles.SmartDelay.Value == true)
	if Options.FastOpeningMoves and tonumber(Options.FastOpeningMoves.Value) then
		CONFIG.FastOpeningMoves = math.clamp(math.floor(tonumber(Options.FastOpeningMoves.Value)), 0, 12)
	end
	if Options.EndgamePieces and tonumber(Options.EndgamePieces.Value) then
		CONFIG.EndgamePieces = math.clamp(math.floor(tonumber(Options.EndgamePieces.Value)), 4, 18)
	end
	if Options.MaxClockLead and tonumber(Options.MaxClockLead.Value) then
		CONFIG.MaxClockLead = math.clamp(math.floor(tonumber(Options.MaxClockLead.Value)), 0, 90)
	end
	CONFIG.AutoFindMatch = (Toggles.AutoFindMatch ~= nil) and (Toggles.AutoFindMatch.Value == true)
	if Options.AutoFindTc and type(Options.AutoFindTc.Value) == "string" then
		CONFIG.AutoFindTc = Options.AutoFindTc.Value
	end
	CONFIG.AutoReloadOnTeleport = (Toggles.AutoReloadOnTeleport == nil) or (Toggles.AutoReloadOnTeleport.Value == true)
	CONFIG.AutoFarm = (Toggles.AutoFarm ~= nil) and (Toggles.AutoFarm.Value == true)
	if Options.FarmLossMode and type(Options.FarmLossMode.Value) == "string" then
		CONFIG.FarmLossMode = Options.FarmLossMode.Value
	end
	if Options.FarmLossAfterElo and tonumber(Options.FarmLossAfterElo.Value) then
		CONFIG.FarmLossAfterElo = math.clamp(math.floor(tonumber(Options.FarmLossAfterElo.Value)), 20, 150)
	end
	if Options.FarmStopAtElo and tonumber(Options.FarmStopAtElo.Value) then
		CONFIG.FarmStopAtElo = math.clamp(math.floor(tonumber(Options.FarmStopAtElo.Value)), 0, 3000)
	end
	CONFIG.FarmHumanBreather = (Toggles.FarmHumanBreather == nil) or (Toggles.FarmHumanBreather.Value == true)
	CONFIG.FarmKeepPositive = (Toggles.FarmKeepPositive == nil) or (Toggles.FarmKeepPositive.Value == true)
	ClientCtx.LastArrowSig = ""
end

-- // ENGINE -> BOARD ASSIST \\ --
local modAssist = Tabs.Main:AddSubTab("Assist", "compass", "Move suggestions and board visuals")
do
	local AssistBox = modAssist:AddGroupbox({
		Side = "Left",
		Name = "Board Assist",
		IconName = "compass",
	})

	AssistBox:AddToggle("BoardAssist", {
		Text = "Enable Assist",
		Default = true,
		Tooltip = "Shows move suggestions and evaluation on the board",
	}):AddKeyPicker("AssistKey", {
		Default = "G",
		Mode = "Toggle",
		SyncToggleState = true,
		Text = "Board Assist",
	}):AddColorPicker("ArrowColor", {
		Default = Color3.fromRGB(232, 121, 155),
		Title = "Arrow Color",
	})

	AssistBox:AddDropdown("VisualLayers", {
		Text = "Visuals",
		Multi = true,
		Values = { "Best Move Arrow", "Opponent Ponder", "Square Highlights", "Eval Bar", "Engine Badge", "Dynamic Mode Colors" },
		Default = { "Best Move Arrow", "Opponent Ponder", "Square Highlights", "Eval Bar", "Engine Badge", "Dynamic Mode Colors" },
		Tooltip = "Which visual guides appear over the board",
	})

	AssistBox:AddDropdown("EngineMode", {
		Text = "Engine",
		Values = {
			Hybrid = "Hybrid (VPS / Cloud / Luau)",
			Stockfish = "Stockfish 19 VPS / Cloud",
			Luau = "Offline Luau (~2000 Elo)",
			LocalWS = "Local Bridge (WS)",
		},
		Default = "Hybrid",
		Tooltip = "Hybrid tries the VPS, then Cloud, then Offline Luau under 8s",
	})

	AssistBox:AddSlider("StockfishDepth", {
		Text = "Search Depth",
		Default = 15,
		Min = 8,
		Max = 18,
		Rounding = 0,
		Suffix = " ply",
		Tooltip = "The VPS supports 18 ply; the cloud fallback clamps to 15",
	})

	local AnalysisBox = modAssist:AddGroupbox({
		Side = "Right",
		Name = "Live Analysis",
		IconName = "activity",
	})

	AnalysisBox:AddLabel("MatchLabel", { Text = "Match: Idle", DoesWrap = false })
	AnalysisBox:AddLabel("EngineLabel", { Text = "Active Engine: Idle", DoesWrap = false })
	AnalysisBox:AddLabel("OpponentLabel", { Text = "Opponent: --", DoesWrap = false })
	AnalysisBox:AddLabel("BestMoveLabel", { Text = "Best Move: --", DoesWrap = false })
	AnalysisBox:AddLabel("EvalLabel", { Text = "Eval: 0.00 / Ready", DoesWrap = false })
	AnalysisBox:AddLabel("LineLabel", { Text = "Line: --", DoesWrap = true })

	AnalysisBox:AddDropdown("PlayStyle", {
		Text = "Play Style",
		Values = {
			GM = "GM (~2600, balanced)",
			SuperGM = "Super-GM (~2850, sharp)",
			Master = "Master (~2350, casual)",
			Full = "Full Engine (~3500, PV1)",
		},
		Default = "GM",
		Tooltip = "MultiPV variety from the VPS, adapted to the opponent's strength",
	})

	AnalysisBox:AddToggle("AntiEngineTurbo", {
		Text = "Anti-Engine Turbo",
		Default = true,
		Tooltip = "Spots engine opponents by Stockfish agreement and cadence, then prefetches replies",
	})
	AnalysisBox:AddToggle("PauseTurboOnSpectate", {
		Text = "Pause Turbo on Spectate",
		Default = true,
		Tooltip = "Pauses turbo while anyone spectates, resumes when they leave",
	})
	AnalysisBox:AddToggle("OnlyMyTurn", {
		Text = "My Turn Only",
		Default = true,
		Tooltip = "Hides arrows while the opponent thinks; ponder still prefetches",
	})
end

-- // ENGINE -> AUTOMATION \\ --
local modAuto = Tabs.Main:AddSubTab("Automation", "bot", "Auto play, queue and pacing")
do
	local AutoBox = modAuto:AddGroupbox({ Side = "Left", Name = "Auto Play", IconName = "bot" })
	local QueueBox = modAuto:AddGroupbox({ Side = "Right", Name = "Match Queue", IconName = "users" })

	AutoBox:AddToggle("AutoPlay", {
		Text = "Auto Play",
		Default = false,
		Risky = true,
		Tooltip = "Plays the best move with simulated mouse input and verified retry",
	})
	AutoBox:AddSlider("AutoDelayMin", {
		Text = "Min Delay",
		Default = 1.0,
		Min = 0.2,
		Max = 5.0,
		Rounding = 1,
		Suffix = "s",
		Compact = true,
		Tooltip = "Minimum random delay before a move",
	})
	AutoBox:AddSlider("AutoDelayMax", {
		Text = "Max Delay",
		Default = 5.0,
		Min = 0.5,
		Max = 10.0,
		Rounding = 1,
		Suffix = "s",
		Compact = true,
		Tooltip = "Maximum random delay before a move",
	})
	AutoBox:AddToggle("AutoNextPuzzle", {
		Text = "Auto Next Puzzle",
		Default = false,
		Tooltip = "Clicks Next with a short pause once a puzzle is done",
	})

	QueueBox:AddToggle("AutoFindMatch", {
		Text = "Auto Find Match",
		Default = false,
		Tooltip = "Queues a new match when idle or after a game; pauses during tournaments",
	})
	QueueBox:AddDropdown("AutoFindTc", {
		Text = "Queue Time Control",
		Values = {
			Selected = "Current Selected",
			["1+0"] = "Bullet 1 min",
			["1+1"] = "Bullet 1 | 1",
			["2+1"] = "Bullet 2 | 1",
			["3+0"] = "Blitz 3 min",
			["3+2"] = "Blitz 3 | 2",
			["5+0"] = "Blitz 5 min",
			["10+0"] = "Rapid 10 min",
			["15+10"] = "Rapid 15 | 10",
			["30+0"] = "Rapid 30 min",
		},
		Default = "Selected",
		Tooltip = "Time control used by Auto Find Match",
	})
end

-- // ENGINE -> ANALYSIS \\ --
local modAnalysis = Tabs.Main:AddSubTab("Analysis", "bar-chart-2", "Cache, cooldowns and recalculation")
do
	local CalcBox = modAnalysis:AddGroupbox({ Side = "Left", Name = "Recalculate", IconName = "refresh-cw" })
	CalcBox:AddButton("Recalculate", function()
		syncConfigFromUI()
		ClientCtx.VpsCooldownUntil = 0
		ClientCtx.VpsFailStreak = 0
		ClientCtx.SfCooldownUntil = 0
		ClientCtx.SfFailStreak = 0
		ClientCtx.AutoGen += 1
		ClientCtx.AutoPending = false
		ClientCtx.LastAutoKey = ""
		ClientCtx.AutoRetryAfter = 0
		cancelPrefetchState()
		local app = ClientCtx.App
		local sess = app and app.session
		if sess and sess.engine then
			local eng = (sess.kind == "analysis" or sess.kind == "review") and sess:engineAt(sess.viewPly) or sess.engine
			if eng and type(eng.getFen) == "function" then
				local okF, fStr = pcall(eng.getFen, eng)
				if okF and type(fStr) == "string" then
					local f4 = fen4Key(fStr)
					ClientCtx.Cache[f4 .. "|sf"] = nil
					ClientCtx.Cache[f4 .. "|sf2"] = nil
					ClientCtx.Cache[f4 .. "|sf3"] = nil
					ClientCtx.Cache[f4 .. "|luau"] = nil
				end
			end
		end
		if triggerRecalc then
			triggerRecalc(true)
		end
	end):AddButton("Clear Cache", function()
		table.clear(ClientCtx.Cache)
		table.clear(ClientCtx.CacheOrder)
		PureChess.clearTT()
		cancelPrefetchState()
		ClientCtx.VpsCooldownUntil = 0
		ClientCtx.VpsFailStreak = 0
		ClientCtx.SfCooldownUntil = 0
		ClientCtx.SfFailStreak = 0
		ClientCtx.AutoGen += 1
		ClientCtx.AutoPending = false
		ClientCtx.LastAutoKey = ""
		ClientCtx.AutoRetryAfter = 0
		Library:Notify({ Title = "Cache Cleared", Description = "Position cache, TT and API cooldowns reset.", Time = 2.5 })
		if triggerRecalc then
			triggerRecalc(true)
		end
	end)
end

-- // AUTO-FARM \\ --
do
	local farmTab = Tabs.Farm:AddSubTab("Elo", "trending-up", "Elo farm, loss shaping and limits")
	local FarmMain = farmTab:AddGroupbox({ Side = "Left",  Name = "Elo Auto-Farm", IconName = "trending-up" })
	local FarmLimits = farmTab:AddGroupbox({ Side = "Right", Name = "Limits",       IconName = "gauge" })

	FarmMain:AddToggle("AutoFarm", {
		Text = "Enable Auto-Farm Elo",
		Default = false,
		Risky = true,
		Tooltip = "Plays rated matches, tracks Elo across teleports and mixes in controlled losses",
	})
	FarmMain:AddDropdown("FarmLossMode", {
		Text = "Loss Style",
		Values = {
			BlunderResign = "Blunder + Resign (natural)",
			PlayWeak = "Play Weak (~900 Elo)",
			LateResign = "Late Resign (move 16-24)",
		},
		Default = "BlunderResign",
		Tooltip = "How a controlled loss is shaped",
	})
	FarmLimits:AddSlider("FarmLossAfterElo", {
		Text = "Loss After Wins",
		Default = 60,
		Min = 20,
		Max = 150,
		Rounding = 0,
		Compact = true,
		Tooltip = "Insert a controlled loss after this many straight wins",
	})
	FarmLimits:AddSlider("FarmStopAtElo", {
		Text = "Stop At Elo",
		Default = 0,
		Min = 0,
		Max = 3000,
		Rounding = 0,
		Compact = true,
		Tooltip = "Stop farming at this Elo (0 = never)",
	})
	FarmLimits:AddToggle("FarmHumanBreather", {
		Text = "Human Breather",
		Default = true,
		Tooltip = "Insert short idle gaps between matches",
	})
	FarmLimits:AddToggle("FarmKeepPositive", {
		Text = "Keep Positive Score",
		Default = true,
		Tooltip = "Never let the shaped record drop below positive",
	})
end

-- // SETTINGS -> GENERAL \\ --
do
	local tabGeneral = Tabs.Settings:AddSubTab("General", "sliders-horizontal", "Menu bind, engine tuning and unload")
	local MenuGroup = tabGeneral:AddGroupbox({
		Side = "Left",
		Name = "Menu & Engine",
		IconName = "sliders-horizontal",
	})
	local PaceGroup = tabGeneral:AddGroupbox({
		Side = "Right",
		Name = "Smart Delay",
		IconName = "clock",
	})

	MenuGroup:AddLabel("Menu Keybind"):AddKeyPicker("MenuKeybind", {
		Default = "RightShift",
		NoUI = true,
		Text = "Menu Keybind",
	})
	MenuGroup:AddToggle("AutoReloadOnTeleport", {
		Text = "Auto-Reload on Teleport",
		Default = true,
		Tooltip = "Re-queues the hub through queue_on_teleport on cross-server matches",
	})
	-- A new id on purpose: configs saved under the old 3..8 slider would cap the new engine
	MenuGroup:AddSlider("LuauMaxPly", {
		Text = "Offline Luau Depth",
		Default = 24,
		Min = 3,
		Max = 30,
		Rounding = 0,
		Suffix = " ply",
		Tooltip = "Depth ceiling for the offline engine; thinking time normally stops it first",
	})
	MenuGroup:AddInput("VpsApiUrl", {
		Text = "Stockfish VPS URL",
		Default = CONFIG.VpsApiUrl,
		Placeholder = "http://your-vps:8765",
		ClearTextOnFocus = false,
		Finished = true,
		Tooltip = "Self-hosted Stockfish endpoint; clear to use the cloud",
	})
	MenuGroup:AddInput("LocalWsUrl", {
		Text = "Local Bridge URL",
		Default = "ws://127.0.0.1:8765",
		Placeholder = "ws://127.0.0.1:8765",
		ClearTextOnFocus = false,
		Finished = true,
		Tooltip = "WebSocket endpoint for the Local Bridge engine",
	})
	MenuGroup:AddButton({
		Text = "Unload BeverlyHub",
		Risky = true,
		Func = function()
			if cleanup then
				cleanup()
			end
		end,
	})

	PaceGroup:AddToggle("AutoAdapt", {
		Text = "Auto-Adapt Strength",
		Default = true,
		Tooltip = "Raises the tier against sharp opponents and eases back when comfortably winning",
	})
	PaceGroup:AddToggle("SmartDelay", {
		Text = "Smart Phase Delay",
		Default = true,
		Tooltip = "Fast in the opening, forced moves and endgames; randomised in the middlegame",
	})
	PaceGroup:AddSlider("FastOpeningMoves", {
		Text = "Fast Opening",
		Default = 5,
		Min = 0,
		Max = 12,
		Rounding = 0,
		Suffix = " moves",
		Compact = true,
		Tooltip = "First N full moves play quickly",
	})
	PaceGroup:AddSlider("EndgamePieces", {
		Text = "Endgame Speedup",
		Default = 10,
		Min = 4,
		Max = 18,
		Rounding = 0,
		Suffix = " pcs",
		Compact = true,
		Tooltip = "Speeds up once this few pieces remain",
	})
	PaceGroup:AddSlider("MaxClockLead", {
		Text = "Max Clock Lead",
		Default = 30,
		Min = 0,
		Max = 90,
		Rounding = 0,
		Suffix = "s",
		Compact = true,
		Tooltip = "Caps the clock advantage (0 = off); skipped in bullet and forced lines",
	})
end

-- // SETTINGS -> THEMES & CONFIGS \\ --
do
	local tabCfg = Tabs.Settings:AddSubTab("Themes & Configs", "palette", "Themes and saved profiles")
	if ThemeManager and SaveManager then
		pcall(function()
			ThemeManager:SetLibrary(Library)
			SaveManager:SetLibrary(Library)
			SaveManager:IgnoreThemeSettings()
			SaveManager:SetIgnoreIndexes({ "MenuKeybind", "VpsApiUrl", "AutoFarm", "AutoPlay", "AutoFindMatch" })
			if type(SaveManager.SetLoadingOrder) == "function" then
				SaveManager:SetLoadingOrder(true, { "Input", "Dropdown", "Slider", "ColorPicker", "KeyPicker", "Toggle" })
			end
			ThemeManager:SetFolder("Fluffy")
			SaveManager:SetFolder("Fluffy/RoChess")
			SaveManager:BuildConfigSection(tabCfg, "folder-cog")
			ThemeManager:ApplyToTab(tabCfg, "palette")
			SaveManager:LoadAutoloadConfig()
		end)
	end
end

syncConfigFromUI()


-- ---------------------------------------------------------------------------
-- Session-only consent (beverlybuild section 5)
-- End of file: after the UI exists, outside every pcall, so it always runs.
-- These ids are also in SetIgnoreIndexes, so they are never persisted.
-- ---------------------------------------------------------------------------
do
    local SESSION_ONLY = { "AutoFarm", "AutoPlay", "AutoFindMatch" }
    for _, optId in ipairs(SESSION_ONLY) do
        CONFIG["Session" .. optId] = false
        local tg = Library and Library.Toggles and Library.Toggles[optId]
        if tg and type(tg.SetValue) == "function" then
            pcall(function() tg:SetValue(false) end)
        end
    end
end

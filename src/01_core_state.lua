--!nocheck
--[[
	BeverlyHub v2.6.0 — RoChess!
	Hybrid Chess Engine (Stockfish 19 VPS + Cloud + Independent Offline Luau Engine)
	RoChess-Native Coach HUD, Broadcast Eval Bar, Spectator Turbo Guard & Auto Next Puzzle
]]

if not game:IsLoaded() then
	pcall(function()
		game.Loaded:Wait()
	end)
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")
local AssetService = game:GetService("AssetService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer or Players.PlayerAdded:Wait()

-- Clean up previous instance on re-execution
local globalEnv = (type(getgenv) == "function" and getgenv()) or _G
if type(globalEnv.__RoChessHubCleanup) == "function" then
	pcall(globalEnv.__RoChessHubCleanup)
end

-- BeverlyLIB pinned to an immutable commit: branch URLs serve stale UI builds
local LIB_REV = "326e5a3"
local LIB_BASE = "https://raw.githubusercontent.com/bevankeren/BeverlyLIB/" .. LIB_REV .. "/"
local LIB_REPO = "https://raw.githubusercontent.com/bevankeren/BeverlyLIB/refs/heads/main/"
local REMOTE_SCRIPT_URL = "https://raw.githubusercontent.com/bevankeren/rochess/main/rochess.lua"
local HUB_VERSION = "2.6.0"

-- ============================================================================
-- 1. CONFIGURATION & RUNTIME ClientCtx
-- ============================================================================
local CONFIG = {
	Enabled = true,
	EngineMode = "Hybrid", -- "Hybrid" | "Stockfish" | "Luau" | "LocalWS"
	PlayStyle = "GM", -- "Full" | "SuperGM" | "GM" | "Master"
	AutoAdapt = true, -- Dynamic Auto-Adapt Strength against strong/engine opponents or worse evals
	StockfishDepth = 15, -- 8..18 (VPS SF19 supports up to 18; stockfish.online clamps to 15)
	LuauMaxDepth = 24, -- 3..30; a ceiling, the time budget normally stops the search first
	LuauTimeBudget = 0.55, -- seconds
	VpsApiUrl = "https://recipes-est-bowl-ones.trycloudflare.com",
	VpsApiKey = "bh_sf19_rochess_7c9a4e2f",
	LocalWsUrl = "ws://127.0.0.1:8765",
	ShowArrows = true,
	ShowPonder = true,
	ShowHighlights = true,
	ShowEvalBar = true,
	ShowEngineBadge = true,
	DynamicModeColors = true, -- Automatically color arrows & highlights by active engine/mode
	ArrowColor = Color3.fromRGB(56, 217, 169),
	OnlyMyTurn = true,
	PuzzleHelper = true,
	AntiEngineTurbo = true, -- Auto-detect engine opponent + ponder prefetch + fast mode
	PauseTurboOnSpectate = true, -- Automatically pause Turbo while spectators are watching, resume when 0
	AutoPlay = false, -- OFF by default
	AutoNextPuzzle = false, -- OFF by default (auto-clicks Next when a puzzle finishes)
	AutoDelayMin = 1.0, -- seconds (middlegame base min)
	AutoDelayMax = 5.0, -- seconds (middlegame base max)
	SmartDelay = true, -- Fast opening & endgame, complexity middlegame, clock-aware cap
	FastOpeningMoves = 5, -- First N full moves play fast
	EndgamePieces = 10, -- Speed up when total pieces on board <= N
	MaxClockLead = 30, -- Max seconds ahead of opponent clock before naturally slowing down (0 = off)
	AutoFindMatch = false, -- OFF by default
	AutoFindTc = "Selected", -- "Selected" or TC id ("1+0", "3+2", etc.)
	AutoReloadOnTeleport = true, -- Re-queue loader automatically on cross-server match teleports
	-- Auto-Farm Elo (Natural Elo Grinder + Anti-Rungkat Controlled Loss)
	AutoFarm = false, -- OFF by default
	FarmLossMode = "BlunderResign", -- "BlunderResign" | "PlayWeak" | "LateResign"
	FarmLossAfterElo = 45, -- Target Elo gained before 1 controlled loss (with +-20% natural jitter)
	FarmStopAtElo = 0, -- Stop auto-farming once rating reaches target (0 = unlimited)
	FarmHumanBreather = true, -- Periodic 20-45s human breather every 5-8 games
	FarmKeepPositive = true, -- Anti-Rungkat Guard: defer throw if expected Elo loss is unsafe
}

-- Re-execution epoch: a new run invalidates every loop of the previous one
local EPOCH = (tonumber(rawget(globalEnv, "__RoChessSessionEpoch")) or 0) + 1
rawset(globalEnv, "__RoChessSessionEpoch", EPOCH)
if type(setthreadidentity) == "function" then
	pcall(setthreadidentity, 8)
end


-- ---------------------------------------------------------------------------
-- Version guard (beverlybuild section 5)
-- The place identity is checked before the library loads or any hook installs.
-- A mismatch warns loudly and can be permanently opted out of per device.
-- ---------------------------------------------------------------------------
do
    -- Measured live on 2026-12-25. The game id covers every place the experience teleports to.
    local EXPECTED_GAME = 10773907070
    local VERIFIED_PLACE = 130878180532794
    local VERIFIED_PLACE_VERSION = 676
    local PROJECT_SLUG = "BeverlyHub/RoChess"
    local PROJECT_NAME = "RoChess"

    local function optedOut()
        local g = (type(getgenv) == "function" and getgenv()) or _G
        if g.DisableVersionCheck == true then return true end
        local flagPath = "Fluffy/" .. PROJECT_SLUG .. "/disable_version_check.txt"
        if type(isfile) == "function" then
            local ok, present = pcall(isfile, flagPath)
            if ok and present then return true end
        end
        return false
    end

    local mismatch = nil
    if game.GameId ~= EXPECTED_GAME then
        mismatch = ("running game %s, verified for %s"):format(tostring(game.GameId), tostring(EXPECTED_GAME))
    elseif game.PlaceId == VERIFIED_PLACE and game.PlaceVersion ~= VERIFIED_PLACE_VERSION then
        mismatch = ("place version %s, verified on %d"):format(tostring(game.PlaceVersion), VERIFIED_PLACE_VERSION)
    end
    if mismatch and not optedOut() then
        warn(("[Fluffy %s] %s. Re-check the board hooks for this build, or create "
            .. "Fluffy/%s/disable_version_check.txt to silence this."):format(PROJECT_NAME, mismatch, PROJECT_SLUG))
    end
end
local ClientCtx = {
	Alive = true,
	EPOCH = EPOCH,
	Unloaded = false,
	Accent = Color3.fromRGB(232, 121, 155),
	Connections = {},
	App = nil,
	Board = nil,
	LastSessionRef = nil,
	LastSessionId = nil,
	SessionStartedAt = 0,
	LastPageSwitchAt = 0,
	LastKey = "",
	TerminalKey = "",
	SearchGen = 0,
	Searching = false,
	SearchStartedAt = 0,
	ActiveStage = nil, -- "vps" | "cloud" | "luau" | "ws" | nil
	MissingResultSince = 0,
	ActiveEngine = "Ready",
	ActiveEngineKind = "idle", -- "idle" | "thinking" | "vpssf" | "gm" | "farm" | "stockfish" | "localws" | "luau" | "fallback" | "book" | "puzzle" | "turbo"
	CurrentResult = nil, -- { best, ponder, evalCp, mate, depth, source, ms, pv, san, fromSq, toSq, promo }
	LastMyTurnResult = nil,
	LastEvalCp = nil,
	LastEvalFlip = nil,
	EvalWhiteCp = 0,
	EvalMate = nil,
	LastArrowSig = "",
	LastAutoKey = "",
	AutoGen = 0,
	AutoPending = false,
	AutoPendingAt = 0,
	AutoExpectedWait = 0,
	AutoRetryAfter = 0,
	LastAutoClickAt = 0,
	WindowFocused = true,
	MenuAutoHiddenNotified = false,
	TeleportQueued = false,
	-- Stockfish API health / circuit breakers (independent for VPS & Public Cloud)
	VpsFailStreak = 0,
	VpsCooldownUntil = 0,
	SfFailStreak = 0,
	SfCooldownUntil = 0,
	-- Speculative Ponder Prefetch
	PrefetchKey = "",
	PrefetchFen4 = "",
	PrefetchGen = 0,
	PrefetchDone = nil, -- { done = false, res = nil, fen4 = "", cacheKey = "", gen = 0 }
	-- Opponent Engine Detector, Clock Pressure & Dynamic Auto-Adapt ClientCtx
	Opp = {
		gameRef = nil,
		gameId = nil,
		lastPly = -1,
		oppTurnStartAt = 0,
		baseMs = nil,
		incMs = 0,
		expectedByPly = {}, -- [ply] = { uci, myUci, myCapture, myToSq, oppFen, source }
		checked = 0,
		hits = 0,
		streak = 0,
		maxStreak = 0,
		fastHits = 0,
		blunders = 0,
		blunderPenalty = 0,
		lastEvalForMe = nil,
		lastEvalSource = nil,
		times = {},
		suspicion = 0,
		suspect = false,
		engineDetected = false,
		clockPressure = false,
		turboActive = false,
		turboReason = nil,
		spectators = 0,
		spectatorPaused = false,
		spectatorNotified = false,
		notified = false,
		adaptTier = nil,
		lastAdaptPly = -1,
	},
	-- Auto Find Match, Auto Next Puzzle & Auto-Farm Elo ClientCtx
	AutoFindOverAt = 0,
	AutoFindLastQueueAt = 0,
	PuzzleDoneKey = "",
	PuzzleDoneAt = 0,
	PuzzleNextDelay = 1.15,
	PuzzleNextClickAt = 0,
	Farm = {
		data = nil,
		activeClass = nil,
		gameRef = nil,
		gameId = nil,
		gameAccounted = false,
		settlingGame = false,
		preMyRating = nil,
		preOppRating = nil,
		preProv = false,
		throwArmed = false,
		phase = "idle", -- "idle" | "opening" | "blunder" | "weak" | "resigning"
		throwStartMove = 10,
		maxBlunderMoves = 6,
		resignMinMove = 14,
		blunderMovesPlayed = 0,
		lastBlunderPly = -1,
		resignGen = 0,
		resignPending = false,
		deferReason = nil,
		breakUntil = 0,
		nextQueueDelay = 0,
		idleSince = 0,
		lastUiUpdate = 0,
		autoEnabledAutoPlay = false,
		autoEnabledAutoFind = false,
	},
	Cache = {},
	CacheOrder = {},
	CacheMax = 384,
	WsConn = nil,
}

local Farm = {} -- Populated after UI helpers; single top-level module for Auto-Farm Elo

local function trackConn(conn)
	table.insert(ClientCtx.Connections, conn)
	return conn
end

local httpRequest = request or http_request or (syn and syn.request) or (http and http.request)
local wsLibrary = WebSocket or (syn and syn.websocket)
local queueOnTeleport = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport) or (fluxus and fluxus.queue_on_teleport)

local function getTeleportLoaderSource()
	if type(globalEnv.__RoChessLoader) == "string" and globalEnv.__RoChessLoader ~= "" then
		return globalEnv.__RoChessLoader
	end
	if type(isfile) == "function" then
		local okF, exists = pcall(isfile, "BeverlyHub/rochess.lua")
		if okF and exists then
			return 'loadstring(readfile("BeverlyHub/rochess.lua"))()'
		end
	end
	return 'loadstring(game:HttpGet("' .. REMOTE_SCRIPT_URL .. '"))()'
end

-- ============================================================================
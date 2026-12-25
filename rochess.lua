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

-- 2. INDEPENDENT PURE LUAU CHESS ENGINE (ZERO DEPENDENCY ON GAME'S Chess.Bot)
-- ============================================================================
local PureChess = {}
do
	local band = bit32.band
	local extract = bit32.extract
	local abs = math.abs
	local floor = math.floor

	local EMPTY, PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING, OFF = 0, 1, 2, 3, 4, 5, 6, 7
	local F_NONE, F_DOUBLE, F_EP, F_OO, F_OOO = 0, 1, 2, 3, 4
	local MATE = 30000
	local INF = 32000

	local KNIGHT_DIRS = { -21, -19, -12, -8, 8, 12, 19, 21 }
	local BISHOP_DIRS = { -11, -9, 9, 11 }
	local ROOK_DIRS = { -10, -1, 1, 10 }
	local KING_DIRS = { -11, -10, -9, -1, 1, 9, 10, 11 }
	local FILES = { "a", "b", "c", "d", "e", "f", "g", "h" }
	local PIECE_LOWER = { "p", "n", "b", "r", "q", "k" }
	local SAN_LETTER = { "", "N", "B", "R", "Q", "K" }
	local CHAR_TO_PIECE = { p = 1, n = 2, b = 3, r = 4, q = 5, k = 6 }

	local SQUARES = table.create(64, 0)
	local SQ64 = table.create(120, 0)
	local PST_IDX_W = table.create(120, 1)
	local PST_IDX_B = table.create(120, 1)
	local CENTER_DIST = table.create(120, 0)
	for rank = 0, 7 do
		for file = 0, 7 do
			local idx64 = rank * 8 + file + 1
			local sq = 22 + file + rank * 10
			SQUARES[idx64] = sq
			SQ64[sq] = idx64
			PST_IDX_W[sq] = (7 - rank) * 8 + file + 1
			PST_IDX_B[sq] = rank * 8 + file + 1
			local df = math.max(3 - file, file - 4)
			local dr = math.max(3 - rank, rank - 4)
			CENTER_DIST[sq] = df + dr
		end
	end
	local PASSED_MG = { 5, 10, 20, 35, 60, 100 }
	local PASSED_EG = { 10, 20, 40, 75, 130, 210 }
	local evalWMinR = table.create(8, 8)
	local evalBMaxR = table.create(8, -1)
	local evalWPawns = table.create(8, 0)
	local evalBPawns = table.create(8, 0)

	local CASTLE_MASK = table.create(120, 15)
	CASTLE_MASK[22] = 13 -- a1
	CASTLE_MASK[26] = 12 -- e1
	CASTLE_MASK[29] = 14 -- h1
	CASTLE_MASK[92] = 7 -- a8
	CASTLE_MASK[96] = 3 -- e8
	CASTLE_MASK[99] = 11 -- h8

	-- PeSTO Tapered Evaluation Tables (MG & EG, a8=1 .. h1=64)
	local MG_VAL = { 82, 337, 365, 477, 1025, 0 }
	local EG_VAL = { 94, 281, 297, 512, 936, 0 }
	local PHASE_W = { 0, 1, 1, 2, 4, 0 }

	local MG_PST = {
		{ -- Pawn
			0,0,0,0,0,0,0,0, 98,134,61,95,68,126,34,-11, -6,7,26,31,65,56,25,-20, -14,13,6,21,23,12,17,-23,
			-27,-2,-5,12,17,6,10,-25, -26,-4,-4,-10,3,3,33,-12, -35,-1,-20,-23,-15,24,38,-22, 0,0,0,0,0,0,0,0,
		},
		{ -- Knight
			-167,-89,-34,-49,61,-97,-15,-107, -73,-41,72,36,23,62,7,-17, -47,60,37,65,84,129,73,44, -9,17,19,53,37,69,18,22,
			-13,4,16,13,28,19,21,-8, -23,-9,12,10,19,17,25,-16, -29,-53,-12,-3,-1,18,-14,-19, -105,-21,-58,-33,-17,-28,-19,-23,
		},
		{ -- Bishop
			-29,4,-82,-37,-25,-42,7,-8, -26,16,-18,-13,30,59,18,-47, -16,37,43,40,35,50,37,-2, -4,5,19,50,37,37,7,-2,
			-6,13,13,26,34,12,10,4, 0,15,15,15,14,27,18,10, 4,15,16,0,7,21,33,1, -33,-3,-14,-21,-13,-12,-39,-21,
		},
		{ -- Rook
			32,42,32,51,63,9,31,43, 27,32,58,62,80,67,26,44, -5,19,26,36,17,45,61,16, -24,-11,7,26,24,35,-8,-20,
			-36,-26,-12,-1,9,-7,6,-23, -45,-25,-16,-17,3,0,-5,-33, -44,-16,-20,-9,-1,11,-6,-71, -19,-13,1,17,16,7,-37,-26,
		},
		{ -- Queen
			-28,0,29,12,59,44,43,45, -24,-39,-5,1,-16,57,28,54, -13,-17,7,8,29,56,47,57, -27,-27,-16,-16,-1,17,-2,1,
			-9,-26,-9,-10,-2,-4,3,-3, -14,2,-11,-2,-5,2,14,5, -35,-8,11,2,8,15,-3,1, -1,-18,-9,10,-15,-25,-31,-50,
		},
		{ -- King
			-65,23,16,-15,-56,-34,2,13, 29,-1,-20,-7,-8,-4,-38,-29, -9,24,2,-16,-20,6,22,-22, -17,-20,-12,-27,-30,-25,-14,-36,
			-49,-1,-27,-39,-46,-44,-33,-51, -14,-14,-22,-46,-44,-30,-15,-27, 1,7,-8,-64,-43,-16,9,8, -15,36,12,-54,8,-28,24,14,
		},
	}

	local EG_PST = {
		{ -- Pawn
			0,0,0,0,0,0,0,0, 178,173,158,134,147,132,165,187, 94,100,85,67,56,53,82,84, 32,24,13,5,-2,4,17,17,
			13,9,-3,-7,-7,-8,3,-1, 4,7,-6,1,0,-5,-1,-8, 13,8,8,10,13,0,2,-7, 0,0,0,0,0,0,0,0,
		},
		{ -- Knight
			-58,-38,-13,-28,-31,-27,-63,-99, -25,-8,-25,-2,-9,-25,-24,-52, -24,-20,10,9,-1,-9,-19,-41, -17,3,22,22,22,11,8,-18,
			-18,-6,16,25,16,17,4,-18, -23,-3,-1,15,10,-3,-20,-22, -42,-20,-10,-5,-2,-20,-23,-44, -29,-51,-23,-15,-22,-18,-50,-64,
		},
		{ -- Bishop
			-14,-21,-11,-8,-7,-9,-17,-24, -8,-4,7,-12,-3,-13,-4,-14, 2,-8,0,-1,-2,6,0,4, -3,9,12,9,14,10,3,2,
			-6,3,13,19,7,10,-3,-9, -12,-3,8,10,13,3,-7,-15, -14,-18,-7,-1,4,-9,-15,-27, -23,-9,-23,-5,-9,-16,-5,-17,
		},
		{ -- Rook
			13,10,18,15,12,12,8,5, 11,13,13,11,-3,3,8,3, 7,7,7,5,4,-3,-5,-3, 4,3,13,1,2,1,-1,2,
			3,5,8,4,-5,-6,-8,-11, -4,0,-5,-1,-7,-12,-8,-16, -6,-6,0,2,-9,-9,-11,-3, -9,2,3,-1,-5,-13,4,-20,
		},
		{ -- Queen
			-9,22,22,27,27,19,10,20, -17,20,32,41,58,25,30,0, -20,6,9,49,47,35,19,9, 3,22,24,45,57,40,57,36,
			-18,28,19,47,31,34,39,23, -16,-27,15,6,9,17,10,5, -22,-23,-30,-16,-16,-23,-36,-32, -33,-28,-22,-43,-5,-32,-20,-41,
		},
		{ -- King
			-74,-35,-18,-18,-11,15,4,-17, -12,17,14,17,17,38,23,11, 10,17,23,15,20,45,44,13, -8,22,24,27,26,33,26,3,
			-18,-4,21,24,27,23,9,-11, -19,-3,11,21,23,16,7,-9, -27,-11,4,13,14,4,-5,-17, -53,-34,-21,-11,-28,-14,-24,-43,
		},
	}

	-- Compact Opening Book (4-field FEN -> { uci, ... })
	local BOOK = {
		["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -"] = { "e2e4", "d2d4", "g1f3", "c2c4" },
		["rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq -"] = { "e7e5", "c7c5", "e7e6", "c7c6" },
		["rnbqkbnr/pppppppp/8/8/3P4/8/PPP1PPPP/RNBQKBNR b KQkq -"] = { "d7d5", "g8f6", "e7e6" },
		["rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq -"] = { "g1f3" },
		["rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -"] = { "b8c6", "g8f6" },
		["r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq -"] = { "f1b5", "f1c4", "d2d4" },
		["r1bqkbnr/pppp1ppp/2n5/1B2p3/4P3/5N2/PPPP1PPP/RNBQK2R b KQkq -"] = { "a7a6", "g8f6" },
		["r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq -"] = { "f8c5", "g8f6" },
		["rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq -"] = { "g1f3", "b1c3" },
		["rnbqkbnr/pp1ppppp/8/2p5/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -"] = { "d7d6", "b8c6", "e7e6" },
		["rnbqkbnr/ppp1pppp/8/3p4/3P4/8/PPP1PPPP/RNBQKBNR w KQkq -"] = { "c2c4", "g1f3", "c1f4" },
		["rnbqkbnr/ppp1pppp/8/3p4/2PP4/8/PP2PPPP/RNBQKBNR b KQkq -"] = { "e7e6", "c7c6" },
		["rnbqkb1r/pppppppp/5n2/8/3P4/8/PPP1PPPP/RNBQKBNR w KQkq -"] = { "c2c4", "g1f3", "c1f4" },
		["rnbqkbnr/pppp1ppp/4p3/8/4P3/8/PPPP1PPP/RNBQKBNR w KQkq -"] = { "d2d4" },
		["rnbqkbnr/pp1ppppp/2p5/8/4P3/8/PPPP1PPP/RNBQKBNR w KQkq -"] = { "d2d4" },
	}

	local function encodeMove(fromSq, toSq, promo, flag)
		return fromSq + toSq * 128 + promo * 16384 + flag * 131072
	end

	function PureChess.sqToAlg(sq)
		return FILES[(sq - 2) % 10 + 1] .. tostring((sq - 22) // 10 + 1)
	end

	function PureChess.algToSq(alg)
		if type(alg) ~= "string" or #alg ~= 2 then
			return nil
		end
		local f = string.byte(alg, 1) - 97
		local r = string.byte(alg, 2) - 49
		if f < 0 or f > 7 or r < 0 or r > 7 then
			return nil
		end
		return 22 + f + r * 10
	end

	function PureChess.algToIndex64(alg)
		local sq = PureChess.algToSq(alg)
		return sq and SQ64[sq] or nil
	end

	function PureChess.index64ToAlg(idx64)
		local sq = SQUARES[idx64]
		return sq and PureChess.sqToAlg(sq) or nil
	end

	function PureChess.moveToUci(m)
		local fromSq = band(m, 127)
		local toSq = extract(m, 7, 7)
		local promo = extract(m, 14, 3)
		local s = PureChess.sqToAlg(fromSq) .. PureChess.sqToAlg(toSq)
		if promo ~= 0 then
			s = s .. PIECE_LOWER[promo]
		end
		return s
	end

	local Board = {}
	Board.__index = Board

	function PureChess.new(fen)
		local self = setmetatable({
			board = table.create(120, OFF),
			kingSq = { [1] = 26, [-1] = 96 },
			side = 1,
			castling = 0,
			ep = 0,
			halfmove = 0,
			fullmove = 1,
			ply = 0,
			uMove = {},
			uCap = {},
			uCastle = {},
			uEp = {},
			uHalf = {},
		}, Board)
		self:loadFen(fen or "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
		return self
	end

	function Board:loadFen(fen)
		local parts = {}
		for tok in string.gmatch(fen, "%S+") do
			parts[#parts + 1] = tok
		end
		local b = self.board
		for i = 1, 120 do
			b[i] = OFF
		end
		for i = 1, 64 do
			b[SQUARES[i]] = EMPTY
		end
		self.kingSq[1] = 0
		self.kingSq[-1] = 0

		local rank, file = 7, 0
		local placement = parts[1] or ""
		for i = 1, #placement do
			local ch = string.sub(placement, i, i)
			if ch == "/" then
				rank -= 1
				file = 0
			else
				local n = tonumber(ch)
				if n then
					file += n
				else
					local low = string.lower(ch)
					local pt = CHAR_TO_PIECE[low]
					if pt and rank >= 0 and file <= 7 then
						local col = (ch ~= low) and 1 or -1
						local sq = 22 + file + rank * 10
						b[sq] = pt * col
						if pt == KING then
							self.kingSq[col] = sq
						end
					end
					file += 1
				end
			end
		end

		self.side = (parts[2] == "b") and -1 or 1
		local cs = parts[3] or "-"
		local cm = 0
		if string.find(cs, "K", 1, true) and b[26] == KING and b[29] == ROOK then cm += 1 end
		if string.find(cs, "Q", 1, true) and b[26] == KING and b[22] == ROOK then cm += 2 end
		if string.find(cs, "k", 1, true) and b[96] == -KING and b[99] == -ROOK then cm += 4 end
		if string.find(cs, "q", 1, true) and b[96] == -KING and b[92] == -ROOK then cm += 8 end
		self.castling = cm

		local epStr = parts[4]
		self.ep = (epStr and epStr ~= "-") and (PureChess.algToSq(epStr) or 0) or 0
		self.halfmove = tonumber(parts[5]) or 0
		self.fullmove = tonumber(parts[6]) or 1
		self.ply = 0
	end

	function Board:getFen()
		local b = self.board
		local ranks = {}
		for r = 7, 0, -1 do
			local row = ""
			local emp = 0
			for f = 0, 7 do
				local pc = b[22 + f + r * 10]
				if pc == EMPTY then
					emp += 1
				else
					if emp > 0 then
						row ..= tostring(emp)
						emp = 0
					end
					local ch = PIECE_LOWER[abs(pc)]
					row ..= (pc > 0) and string.upper(ch) or ch
				end
			end
			if emp > 0 then
				row ..= tostring(emp)
			end
			ranks[#ranks + 1] = row
		end
		local cs = ""
		if band(self.castling, 1) ~= 0 then cs ..= "K" end
		if band(self.castling, 2) ~= 0 then cs ..= "Q" end
		if band(self.castling, 4) ~= 0 then cs ..= "k" end
		if band(self.castling, 8) ~= 0 then cs ..= "q" end
		if cs == "" then cs = "-" end
		local epStr = (self.ep ~= 0) and PureChess.sqToAlg(self.ep) or "-"
		return table.concat(ranks, "/")
			.. " " .. (self.side == 1 and "w" or "b")
			.. " " .. cs
			.. " " .. epStr
			.. " " .. tostring(self.halfmove)
			.. " " .. tostring(self.fullmove)
	end

	function Board:isAttacked(sq, bySide)
		local b = self.board
		-- Pawns
		if bySide == 1 then
			if b[sq - 9] == 1 or b[sq - 11] == 1 then return true end
		else
			if b[sq + 9] == -1 or b[sq + 11] == -1 then return true end
		end
		-- Knights
		local kn = 2 * bySide
		for i = 1, 8 do
			if b[sq + KNIGHT_DIRS[i]] == kn then return true end
		end
		-- Bishops / Queens
		local bi, qu = 3 * bySide, 5 * bySide
		for i = 1, 4 do
			local dir = BISHOP_DIRS[i]
			local cur = sq + dir
			while true do
				local pc = b[cur]
				if pc ~= 0 then
					if pc == bi or pc == qu then return true end
					break
				end
				cur += dir
			end
		end
		-- Rooks / Queens
		local rk = 4 * bySide
		for i = 1, 4 do
			local dir = ROOK_DIRS[i]
			local cur = sq + dir
			while true do
				local pc = b[cur]
				if pc ~= 0 then
					if pc == rk or pc == qu then return true end
					break
				end
				cur += dir
			end
		end
		-- King
		local kg = 6 * bySide
		for i = 1, 8 do
			if b[sq + KING_DIRS[i]] == kg then return true end
		end
		return false
	end

	function Board:inCheck()
		local ksq = self.kingSq[self.side]
		return ksq ~= 0 and self:isAttacked(ksq, -self.side)
	end

	function Board:genPseudo(out, capturesOnly)
		local n = 0
		local b = self.board
		local side = self.side
		local ep = self.ep

		for i = 1, 64 do
			local sq = SQUARES[i]
			local pc = b[sq]
			if pc ~= 0 and (pc > 0) == (side > 0) then
				local pt = abs(pc)
				if pt == PAWN then
					local dir = side * 10
					local rank = (sq - 22) // 10
					local promoRank = (side == 1) and 6 or 1
					local startRank = (side == 1) and 1 or 6

					-- Captures & EP (unrolled: zero per-pawn table allocation)
					for ci = -1, 1, 2 do
						local toSq = sq + dir + ci
						local cap = b[toSq]
						if cap ~= OFF and cap ~= 0 and (cap > 0) ~= (side > 0) then
							if rank == promoRank then
								n += 1; out[n] = encodeMove(sq, toSq, QUEEN, F_NONE)
								n += 1; out[n] = encodeMove(sq, toSq, KNIGHT, F_NONE)
								n += 1; out[n] = encodeMove(sq, toSq, ROOK, F_NONE)
								n += 1; out[n] = encodeMove(sq, toSq, BISHOP, F_NONE)
							else
								n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
							end
						elseif toSq == ep and ep ~= 0 then
							n += 1; out[n] = encodeMove(sq, toSq, 0, F_EP)
						end
					end

					-- Quiet pushes & quiet promotions
					local one = sq + dir
					if b[one] == EMPTY then
						if rank == promoRank then
							n += 1; out[n] = encodeMove(sq, one, QUEEN, F_NONE)
							if not capturesOnly then
								n += 1; out[n] = encodeMove(sq, one, KNIGHT, F_NONE)
								n += 1; out[n] = encodeMove(sq, one, ROOK, F_NONE)
								n += 1; out[n] = encodeMove(sq, one, BISHOP, F_NONE)
							end
						elseif not capturesOnly then
							n += 1; out[n] = encodeMove(sq, one, 0, F_NONE)
							if rank == startRank then
								local two = sq + dir * 2
								if b[two] == EMPTY then
									n += 1; out[n] = encodeMove(sq, two, 0, F_DOUBLE)
								end
							end
						end
					end
				elseif pt == KNIGHT then
					for d = 1, 8 do
						local toSq = sq + KNIGHT_DIRS[d]
						local cap = b[toSq]
						if cap ~= OFF then
							if cap == EMPTY then
								if not capturesOnly then
									n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
								end
							elseif (cap > 0) ~= (side > 0) then
								n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
							end
						end
					end
				elseif pt == KING then
					for d = 1, 8 do
						local toSq = sq + KING_DIRS[d]
						local cap = b[toSq]
						if cap ~= OFF then
							if cap == EMPTY then
								if not capturesOnly then
									n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
								end
							elseif (cap > 0) ~= (side > 0) then
								n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
							end
						end
					end
					-- Castling
					if not capturesOnly then
						local cs = self.castling
						if side == 1 and sq == 26 then
							if band(cs, 1) ~= 0 and b[27] == EMPTY and b[28] == EMPTY and b[29] == ROOK then
								if not self:isAttacked(26, -1) and not self:isAttacked(27, -1) and not self:isAttacked(28, -1) then
									n += 1; out[n] = encodeMove(26, 28, 0, F_OO)
								end
							end
							if band(cs, 2) ~= 0 and b[25] == EMPTY and b[24] == EMPTY and b[23] == EMPTY and b[22] == ROOK then
								if not self:isAttacked(26, -1) and not self:isAttacked(25, -1) and not self:isAttacked(24, -1) then
									n += 1; out[n] = encodeMove(26, 24, 0, F_OOO)
								end
							end
						elseif side == -1 and sq == 96 then
							if band(cs, 4) ~= 0 and b[97] == EMPTY and b[98] == EMPTY and b[99] == -ROOK then
								if not self:isAttacked(96, 1) and not self:isAttacked(97, 1) and not self:isAttacked(98, 1) then
									n += 1; out[n] = encodeMove(96, 98, 0, F_OO)
								end
							end
							if band(cs, 8) ~= 0 and b[95] == EMPTY and b[94] == EMPTY and b[93] == EMPTY and b[92] == -ROOK then
								if not self:isAttacked(96, 1) and not self:isAttacked(95, 1) and not self:isAttacked(94, 1) then
									n += 1; out[n] = encodeMove(96, 94, 0, F_OOO)
								end
							end
						end
					end
				else
					-- Sliders: Bishop (3), Rook (4), Queen (5)
					if pt == BISHOP or pt == QUEEN then
						for d = 1, 4 do
							local dir = BISHOP_DIRS[d]
							local toSq = sq + dir
							while true do
								local cap = b[toSq]
								if cap == EMPTY then
									if not capturesOnly then
										n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
									end
								else
									if cap ~= OFF and (cap > 0) ~= (side > 0) then
										n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
									end
									break
								end
								toSq += dir
							end
						end
					end
					if pt == ROOK or pt == QUEEN then
						for d = 1, 4 do
							local dir = ROOK_DIRS[d]
							local toSq = sq + dir
							while true do
								local cap = b[toSq]
								if cap == EMPTY then
									if not capturesOnly then
										n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
									end
								else
									if cap ~= OFF and (cap > 0) ~= (side > 0) then
										n += 1; out[n] = encodeMove(sq, toSq, 0, F_NONE)
									end
									break
								end
								toSq += dir
							end
						end
					end
				end
			end
		end
		return n
	end

	function Board:makeMove(m)
		local b = self.board
		local side = self.side
		local fromSq = band(m, 127)
		local toSq = extract(m, 7, 7)
		local promo = extract(m, 14, 3)
		local flag = extract(m, 17, 3)

		local ply = self.ply + 1
		self.ply = ply
		self.uMove[ply] = m
		local cap = b[toSq]
		self.uCap[ply] = cap
		self.uCastle[ply] = self.castling
		self.uEp[ply] = self.ep
		self.uHalf[ply] = self.halfmove
		self.ep = 0

		local pc = b[fromSq]
		b[fromSq] = EMPTY
		b[toSq] = (promo ~= 0) and (promo * side) or pc

		if abs(pc) == KING then
			self.kingSq[side] = toSq
		end

		if flag == F_EP then
			b[toSq - side * 10] = EMPTY
		elseif flag == F_DOUBLE then
			self.ep = fromSq + side * 10
		elseif flag == F_OO then
			local rFrom = (side == 1) and 29 or 99
			local rTo = (side == 1) and 27 or 97
			b[rTo] = b[rFrom]
			b[rFrom] = EMPTY
		elseif flag == F_OOO then
			local rFrom = (side == 1) and 22 or 92
			local rTo = (side == 1) and 25 or 95
			b[rTo] = b[rFrom]
			b[rFrom] = EMPTY
		end

		self.castling = band(self.castling, band(CASTLE_MASK[fromSq], CASTLE_MASK[toSq]))
		if abs(pc) == PAWN or cap ~= EMPTY or flag == F_EP then
			self.halfmove = 0
		else
			self.halfmove += 1
		end
		if side == -1 then
			self.fullmove += 1
		end
		self.side = -side
	end

	function Board:undoMove()
		local ply = self.ply
		self.ply = ply - 1
		local side = -self.side
		self.side = side

		local m = self.uMove[ply]
		local fromSq = band(m, 127)
		local toSq = extract(m, 7, 7)
		local promo = extract(m, 14, 3)
		local flag = extract(m, 17, 3)

		local b = self.board
		local moved = (promo ~= 0) and (PAWN * side) or b[toSq]
		b[fromSq] = moved
		b[toSq] = self.uCap[ply]

		if abs(moved) == KING then
			self.kingSq[side] = fromSq
		end

		if flag == F_EP then
			b[toSq - side * 10] = -side
		elseif flag == F_OO then
			local rFrom = (side == 1) and 29 or 99
			local rTo = (side == 1) and 27 or 97
			b[rFrom] = b[rTo]
			b[rTo] = EMPTY
		elseif flag == F_OOO then
			local rFrom = (side == 1) and 22 or 92
			local rTo = (side == 1) and 25 or 95
			b[rFrom] = b[rTo]
			b[rTo] = EMPTY
		end

		self.castling = self.uCastle[ply]
		self.ep = self.uEp[ply]
		self.halfmove = self.uHalf[ply]
		if side == -1 then
			self.fullmove -= 1
		end
	end

	function Board:legalMoves()
		local pseudo = {}
		local cnt = self:genPseudo(pseudo, false)
		local legal = {}
		local side = self.side
		for i = 1, cnt do
			local m = pseudo[i]
			self:makeMove(m)
			if not self:isAttacked(self.kingSq[side], -side) then
				legal[#legal + 1] = m
			end
			self:undoMove()
		end
		return legal
	end

	function Board:moveFromUci(uci)
		if type(uci) ~= "string" or #uci < 4 then return nil end
		local fromSq = PureChess.algToSq(string.sub(uci, 1, 2))
		local toSq = PureChess.algToSq(string.sub(uci, 3, 4))
		if not fromSq or not toSq then return nil end
		local promoCh = string.lower(string.sub(uci, 5, 5))
		local promo = (promoCh ~= "") and (CHAR_TO_PIECE[promoCh] or 0) or 0
		for _, m in ipairs(self:legalMoves()) do
			if band(m, 127) == fromSq and extract(m, 7, 7) == toSq and extract(m, 14, 3) == promo then
				return m
			end
		end
		return nil
	end

	function Board:moveToSan(m)
		local b = self.board
		local fromSq = band(m, 127)
		local toSq = extract(m, 7, 7)
		local promo = extract(m, 14, 3)
		local flag = extract(m, 17, 3)
		local pc = b[fromSq]
		local pt = abs(pc)
		local san
		if flag == F_OO then
			san = "O-O"
		elseif flag == F_OOO then
			san = "O-O-O"
		else
			local isCap = (b[toSq] ~= EMPTY) or (flag == F_EP)
			if pt == PAWN then
				san = isCap and (FILES[(fromSq - 2) % 10 + 1] .. "x" .. PureChess.sqToAlg(toSq)) or PureChess.sqToAlg(toSq)
				if promo ~= 0 then
					san = san .. "=" .. SAN_LETTER[promo]
				end
			else
				local ambig, sameFile, sameRank = false, false, false
				for _, lm in ipairs(self:legalMoves()) do
					local lf = band(lm, 127)
					if lf ~= fromSq and extract(lm, 7, 7) == toSq and b[lf] == pc then
						ambig = true
						if (lf - 2) % 10 == (fromSq - 2) % 10 then sameFile = true end
						if (lf - 22) // 10 == (fromSq - 22) // 10 then sameRank = true end
					end
				end
				local dis = ""
				if ambig then
					if not sameFile then
						dis = FILES[(fromSq - 2) % 10 + 1]
					elseif not sameRank then
						dis = tostring((fromSq - 22) // 10 + 1)
					else
						dis = PureChess.sqToAlg(fromSq)
					end
				end
				san = SAN_LETTER[pt] .. dis .. (isCap and "x" or "") .. PureChess.sqToAlg(toSq)
			end
		end
		self:makeMove(m)
		if self:inCheck() then
			san = san .. (#self:legalMoves() == 0 and "#" or "+")
		end
		self:undoMove()
		return san
	end

	function Board:evaluate()
		local b = self.board
		local mgW, mgB, egW, egB, phase = 0, 0, 0, 0, 0
		local bishW, bishB = 0, 0
		local wPCount, bPCount = 0, 0
		for f = 1, 8 do
			evalWMinR[f] = 8
			evalBMaxR[f] = -1
		end
		for i = 1, 64 do
			local sq = SQUARES[i]
			local pc = b[sq]
			if pc > 0 then
				local idx = PST_IDX_W[sq]
				mgW += MG_VAL[pc] + MG_PST[pc][idx]
				egW += EG_VAL[pc] + EG_PST[pc][idx]
				phase += PHASE_W[pc]
				if pc == BISHOP then
					bishW += 1
				elseif pc == PAWN then
					wPCount += 1
					evalWPawns[wPCount] = sq
					local fi = (sq - 2) % 10 + 1
					local r = (sq - 22) // 10
					if r < evalWMinR[fi] then evalWMinR[fi] = r end
				end
			elseif pc < 0 then
				local pt = -pc
				local idx = PST_IDX_B[sq]
				mgB += MG_VAL[pt] + MG_PST[pt][idx]
				egB += EG_VAL[pt] + EG_PST[pt][idx]
				phase += PHASE_W[pt]
				if pt == BISHOP then
					bishB += 1
				elseif pt == PAWN then
					bPCount += 1
					evalBPawns[bPCount] = sq
					local fi = (sq - 2) % 10 + 1
					local r = (sq - 22) // 10
					if r > evalBMaxR[fi] then evalBMaxR[fi] = r end
				end
			end
		end
		if bishW >= 2 then mgW += 30; egW += 45 end
		if bishB >= 2 then mgB += 30; egB += 45 end

		-- Passed-pawn bonus (zero-alloc via per-file min/max opposing rank arrays)
		for i = 1, wPCount do
			local sq = evalWPawns[i]
			local fi = (sq - 2) % 10 + 1
			local r = (sq - 22) // 10
			if (fi == 1 or evalBMaxR[fi - 1] <= r) and evalBMaxR[fi] <= r and (fi == 8 or evalBMaxR[fi + 1] <= r) then
				mgW += PASSED_MG[r] or 0
				egW += PASSED_EG[r] or 0
			end
		end
		for i = 1, bPCount do
			local sq = evalBPawns[i]
			local fi = (sq - 2) % 10 + 1
			local r = (sq - 22) // 10
			if (fi == 1 or evalWMinR[fi - 1] >= r) and evalWMinR[fi] >= r and (fi == 8 or evalWMinR[fi + 1] >= r) then
				local relR = 7 - r
				mgB += PASSED_MG[relR] or 0
				egB += PASSED_EG[relR] or 0
			end
		end

		-- Endgame mop-up: drive enemy king to corner & close king distance when winning
		if phase <= 6 then
			local rawEg = egW - egB
			if rawEg > 220 or rawEg < -220 then
				local winCol = (rawEg > 0) and 1 or -1
				local winK = self.kingSq[winCol]
				local loseK = self.kingSq[-winCol]
				if winK ~= 0 and loseK ~= 0 then
					local wf, wr = (winK - 2) % 10, (winK - 22) // 10
					local lf, lr = (loseK - 2) % 10, (loseK - 22) // 10
					local md = abs(wf - lf) + abs(wr - lr)
					local mopUp = CENTER_DIST[loseK] * 14 + (14 - md) * 6
					if winCol == 1 then
						egW += mopUp
					else
						egB += mopUp
					end
				end
			end
		end

		local mg = mgW - mgB
		local eg = egW - egB
		if phase > 24 then phase = 24 end
		local score = floor((mg * phase + eg * (24 - phase)) / 24)
		return score * self.side
	end

	local function fen4(fen)
		local p = string.split(fen, " ")
		return (p[1] or "") .. " " .. (p[2] or "w") .. " " .. (p[3] or "-") .. " " .. (p[4] or "-")
	end

	-- Instant opening-book move in the same result shape as a search, or nil
	function PureChess.bookMove(board, fen)
		local bookList = BOOK[fen4(fen)]
		if not bookList or #bookList == 0 then
			return nil
		end
		local pick = bookList[math.random(1, #bookList)]
		local bm = board:moveFromUci(pick)
		if not bm then
			return nil
		end
		return {
			best = pick,
			ponder = nil,
			evalCp = 25 * board.side,
			mate = nil,
			depth = 0,
			nodes = 0,
			ms = 1,
			pv = { pick },
			san = board:moveToSan(bm),
			source = "Book",
		}
	end

	-- Plausible Human-Like Blunder / Weak-Play Picker (never touches main TT; ~4-12ms)
	function PureChess.pickHumanBlunder(fen, minDropCp, maxDropCp, opts)
		local t0 = os.clock()
		local board = PureChess.new(fen)
		local legal = board:legalMoves()
		local cnt = #legal
		if cnt == 0 then
			return nil
		end

		local mySide = board.side
		local oppSide = -mySide
		local minDrop = minDropCp or 250
		local maxDrop = maxDropCp or 650
		local allowMateIn1 = (type(opts) == "table" and opts.allowMateIn1 == true)
		local inCheckNow = board:inCheck()

		local totalPieces = 0
		for i = 1, 64 do
			if board.board[SQUARES[i]] ~= EMPTY then
				totalPieces += 1
			end
		end

		if cnt == 1 then
			local onlyM = legal[1]
			local onlyUci = PureChess.moveToUci(onlyM)
			local sc = board:evaluate() * mySide
			return {
				best = onlyUci,
				ponder = nil,
				evalCp = sc,
				mate = nil,
				depth = 1,
				ms = math.floor((os.clock() - t0) * 1000),
				pv = { onlyUci },
				san = board:moveToSan(onlyM),
				source = "FarmBlunder",
				blunderDropCp = 0,
				engineLabel = "Farm · Forced",
				engineKind = "farm",
			}
		end

		local nodes = 0
		local lastYield = t0
		local cands = {}
		local bestScore = -INF
		local oppBuf = {}
		local capBuf = {}

		for i = 1, cnt do
			local m = legal[i]
			local fromSq = band(m, 127)
			local toSq = extract(m, 7, 7)
			local flag = extract(m, 17, 3)
			local pc = board.board[fromSq]
			local pt = abs(pc)
			local isCap = (board.board[toSq] ~= EMPTY) or (flag == F_EP)
			local fromRank = (fromSq - 22) // 10
			local toRank = (toSq - 22) // 10
			local isAdvance = (mySide == 1 and toRank > fromRank) or (mySide == -1 and toRank < fromRank)
			local isEdgeRook = (pt == ROOK) and (not isCap) and (fromRank == toRank) and (fromRank == 0 or fromRank == 7)

			board:makeMove(m)
			local givesCheck = board:inCheck()

			local oppCnt = board:genPseudo(oppBuf, false)
			local oppLegal = 0
			local worstForMe = INF
			local allowsMate1 = false

			for j = 1, oppCnt do
				local r = oppBuf[j]
				board:makeMove(r)
				if not board:isAttacked(board.kingSq[oppSide], mySide) then
					oppLegal += 1
					nodes += 1
					local scoreForMe
					if board:inCheck() then
						local myReplies = board:legalMoves()
						if #myReplies == 0 then
							allowsMate1 = true
							scoreForMe = -MATE + 2
						else
							scoreForMe = board:evaluate()
						end
					else
						scoreForMe = board:evaluate()
						local cCnt = board:genPseudo(capBuf, true)
						for k = 1, cCnt do
							local cm = capBuf[k]
							board:makeMove(cm)
							if not board:isAttacked(board.kingSq[mySide], oppSide) then
								local recScore = -board:evaluate()
								if recScore > scoreForMe then
									scoreForMe = recScore
								end
							end
							board:undoMove()
						end
					end
					if scoreForMe < worstForMe then
						worstForMe = scoreForMe
					end
				end
				board:undoMove()
				if band(nodes, 1023) == 0 then
					local now = os.clock()
					if now - lastYield >= 0.012 then
						lastYield = now
						task.wait()
					end
				end
			end

			local deliversMate = false
			if oppLegal == 0 then
				if givesCheck then
					deliversMate = true
					worstForMe = MATE - 1
				else
					worstForMe = 0
				end
			end
			board:undoMove()

			if worstForMe > bestScore then
				bestScore = worstForMe
			end
			cands[#cands + 1] = {
				m = m,
				score = worstForMe,
				allowsMate1 = allowsMate1,
				deliversMate = deliversMate,
				pt = pt,
				flag = flag,
				isCap = isCap,
				givesCheck = givesCheck,
				isAdvance = isAdvance,
				isEdgeRook = isEdgeRook,
			}
		end

		local midDrop = (minDrop + maxDrop) * 0.5
		local dropSpan = math.max(80, maxDrop - minDrop)
		for _, c in ipairs(cands) do
			local drop = math.max(0, bestScore - c.score)
			c.drop = drop
			local p = 0
			if c.pt == KING and c.flag ~= F_OO and c.flag ~= F_OOO and totalPieces > 12 and not inCheckNow then
				p -= 400
			end
			if c.isEdgeRook then
				p -= 120
			end
			if drop > 950 then
				p -= 80
			end
			if c.isAdvance then
				p += 80
			end
			if c.isCap or c.givesCheck then
				p += 70
			end
			if c.pt == PAWN or c.pt == KNIGHT or c.pt == BISHOP or c.pt == QUEEN then
				p += 45
			end
			p += 50 * math.max(0, 1 - abs(drop - midDrop) / dropSpan)
			c.plaus = p
		end

		local function pickFromPool(pool)
			if #pool == 0 then
				return nil
			end
			table.sort(pool, function(a, b)
				return a.plaus > b.plaus
			end)
			local topN = math.min(#pool, 3)
			local weights = { 55, 30, 15 }
			local totalW = 0
			for idx = 1, topN do
				totalW += weights[idx]
			end
			local roll = math.random() * totalW
			local acc = 0
			for idx = 1, topN do
				acc += weights[idx]
				if roll <= acc then
					return pool[idx]
				end
			end
			return pool[1]
		end

		local pool1, pool2, pool3, pool4 = {}, {}, {}, {}
		for _, c in ipairs(cands) do
			if not c.deliversMate then
				pool4[#pool4 + 1] = c
				if not c.allowsMate1 and c.drop >= minDrop and c.drop <= maxDrop then
					pool1[#pool1 + 1] = c
				elseif not c.allowsMate1 and c.drop >= 130 and c.drop <= 880 then
					pool2[#pool2 + 1] = c
				end
				if (allowMateIn1 or not c.allowsMate1) and c.drop >= 50 then
					pool3[#pool3 + 1] = c
				end
			end
		end

		local picked = pickFromPool(pool1) or pickFromPool(pool2) or pickFromPool(pool3)
		if not picked then
			if #pool4 > 0 then
				table.sort(pool4, function(a, b)
					return a.score < b.score
				end)
				picked = pool4[1]
			else
				picked = cands[1]
			end
		end

		local bestUci = PureChess.moveToUci(picked.m)
		local whiteScore = picked.score * mySide
		local mateVal = nil
		if abs(whiteScore) > MATE - 200 then
			local pliesToMate = MATE - abs(whiteScore)
			local movesToMate = math.max(1, math.ceil(pliesToMate / 2))
			mateVal = (whiteScore > 0) and movesToMate or -movesToMate
		end

		return {
			best = bestUci,
			ponder = nil,
			evalCp = whiteScore,
			mate = mateVal,
			depth = 2,
			ms = math.floor((os.clock() - t0) * 1000),
			pv = { bestUci },
			san = board:moveToSan(picked.m),
			source = "FarmBlunder",
			blunderDropCp = picked.drop,
			engineLabel = string.format("Farm · Blunder (-%dcp)", picked.drop),
			engineKind = "farm",
		}
	end
end

-- ============================================================================

-- 2a. EVALUATION NETWORK WEIGHTS (768 inputs -> 36 x 2 perspectives -> 1)
-- Trained offline on self-play positions of this engine. Two base-64 digits per weight
-- (value + 2048): 768 x 36 input weights, 36 biases, 72 output weights.
-- ============================================================================
do
	local create = vector.create
	local DIGITS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local value = {}
	for i = 1, #DIGITS do
		value[string.byte(DIGITS, i)] = i - 1
	end
	local packed = string.gsub([[
gMgLf7f1f3fzf3gJgCgBgDgNgNf/gEgMgHf8gEf2gHgLgNfyfyf6f1f9f6gJgFgEgJgMgLgCgNgKgGfzgEgJgGgMf/f8f7gGf+f1gHgKgOf7gFgHgIgDf2f8fygJgJgGgMgJfygMgAgKgBgM
gDgOfzgFgLgJgHf0gJf4gAf9gJgGf0gAf4f+f5gEf/gIf/gCgGgGf3gMgBfyf2gKgIf9gMf6gDfyf2f+gAgHf8f8gKgAgMfyf9f5f7f8gCgJf3gNf1f0gFgHgJgOgCgGgOgNgEgMgLf9gAf7
f8gIgGf7gAf0f4gMf5gIgIgGgAf+gMgHgNgFgBf8f5f8gGgEf8fzgAf0f4f0f8gJgEfzf7f4gIf2gIgFgKf1gNf5f1f+gMf1f7f7gJf8gMgIfzf0f3gMf6f7gEf+f0f5f2gIgAf/gFf0gKf0
gEf7gCf3gGgKf5fzgMgCf+gCfyf/gNgNgEf8gAgLgFf+gAgOgMgJgAgNf0f9gCf9gDf6gNf/f+gIf5gCf0f8gAgEf/gHfygMgGgBgGgBgHf0f+f1fygEgMf+gIf0f2f2f7f0gDgLf8f2f2gM
gBf4gTgOf+gJgAgDgGgIf+f8gUgFgbgcgLf4f9gGgHgAgKgVf/gLgUgLf3gGgQf9f+f1gCfvgEgQgJgMgBgUf7gRgTgAgFf+gCgEgNgFgTf6gEgPgQgPgLgPgHgSf/gDgAgAgQf3gIgKf1f+
f6gBgEgGgLgKf7gNf/f6f0fwf/gIgRgEf/f9f4gGgSgOgKgNfxgRgDgHgAgBgGf5f8fvf0gHf6fkf5gDgHgVfygJgGf5f/f8gIf7gbf8gAf+ftgFgIf9f7gOgUf3f8f+f9gBgBf3f/f+gMfd
f7f6gCgIf3gKfsf6f9gRgFf1gNgDgngBfwf5f7fpgVf6gOgBf8gAf+fwf4f+gCf/f8gAfyfdf3gEfygIgHgVf3gLgKf/fxgHgNgKgMf2gCfyf+f9f3gGgNgCgMf+gRgEgFgJgLgBf/f/gIfm
gUgPgFgFf0gEf8gJgHfsf3gMgNgDf1gAgLf2gNgGf1f2gCgNgBf0gFf2gHgJf5gFgDf+gQfUgRgIf/gGf4gSf+f5gLfyf9gAgSgKgXgFgNgCgJgIgKfzgIgPgMf8f6gDgLgQf5gHgMf6gCfH
gEgCgLgNgBgKf5gHgMgRfwgBgOf9gKgHgWfygQgGgNgQgFgBf6gGgQgBf4gMgJgCgBf7gDfxgFgGgBgQgQgKf+gKgMgBf/f5gLgAgUgGgBf/gIgUgMgQf3gRfvgcgKf5gCgSgEf7gKgLf2fz
gDgOf1gCgHgAf/gIgRf4gOfvgNgCgLgLgPfuf0gBgFgNgmgHf2gIgBgLf9gKf/gDgJf5fsgEf8f/gBgHf6gMf4gIgBfxgJf0gHgBgRgKf+gGgMgNgFgGgOgMgKf+gCgGgAf7f4f5gIfzf3fy
gEftf9gHf7gPfsf8gIgVgJfxgYgAgMgFgRgEgDgAgYgGgCgGf2f+gGgHf8f6gOgBgIf9gTfwgEgKf5gBgCgBf2gVgPf/gKgIgQgDgTgDf3f1gDf+gDf+gIgHgIgCgNf/gRgIgBgLgCf/gPfv
gQgGf+gLfwgPf3gKgLf7ftgZgFgAgIgUgCgGgHgIf2f4gMgQf2f3f+f8gFgTgNgJgQgQgEfigJgFf7gHf2gEf9f6gIf2f8gFgVgEgBgDgOgEgSgRf3gRgSgLgCf/gHf5gDgMf2gKgLf+gLfT
gHf4gGgJf7gIf+gSgCgRfuf6gLgIgcf9gPfvgDgTgJgUgZgMf1gQgTf9f3gFgGgCgJf3gGf6gMgIgDgDf3gKf3gRgNgBgDgHgMgCgOgOgMgBgEgHgXgCgLgGgGgOf9f/f0gEgNgIgCgGgFf1
gJgaf0gJf/f/f3gMgRfyfzgAf+gCgXgTgMgHgIgLgQgPgZgOf8gTgBgEf6f9f2f9gKf9gBf6gRgKf/gCgBgIf7gAgBfxgQf9gaf7gKf/gIgDgGgFgHgDgYgDf+f+gVf8f4gGf/gEf+fzgAf5
gEgQgAgIf+gQf6f9f+gWgEf9f9gDgQgRf8gDgCgAgOgGf8gIgCgCgUgCf3f+gBgKf+gIgHf9gRgAgJgIf+gTf+f+gGf/f/gCgYgKgTgNgPgBgBgLgMgBgNgGgJgBgGgBf9gDgLgHgBf7gafz
gYgSgGgMf9gHf4gBgHf7f5f4gKgFgNgLgGgIf8gJgBgJgKgBgDgIgJgEgLf9gAgCgFgDgTfYf4gUgJgIf/gRf/fxgJfyf5gIgNgAgWgOgCgLgXgEgKgMgQgSgIf9f7gEgCgSgKgDgDgGgQfn
gYgTgAgIf1gFfWgJgDgTfqgHgcgCgcgZgZfegCgTgVgHgdgggDgRgQf6gAgMfhgLgFfngJfxgcgMgEgLf+gRfmgbgcgLftgOgIf7glf6gZgEf6gSgWgGgPggf/gEgDf8gIgSfxgFgLf3gRfu
gDgRgFgPgHgfgEgHgGgFfzgGgEf+gif4gNfbgDf2gIgKgSgMgLgKgEgFgAgIgCgRgBf7gVf4gTgBgKgLf1gKgFgMgJgLgAgZgKf1gSgKgPgUgFf0f9gGgVgSgEf1gUgBgDgHf6f9gEfsgjf8
gHgVgKgMgHgPgMgDgCf3f9gKgFf7ghgRgRgAgVgNgEgBggf5gFf9gPgEgEf9gSgJgJf9gNfwgRgNgHgQgKgZgWgDgGgLf8gFgbgFgQgUgDgFgGgTf9gEgPgUgKf9gLgJgCgGgIgFgKgIgNfk
gMgHgNgBgNgNgUgDgBfhf5gDgDgEgWgQgIgCgXgGgFgQgGgLgBgJfrgAgGf8gHgLgDgLgLfVgefwgLgUgRgegFfqgTfVf0gJgIgPgcghgBgEgEgJgVgXgYgGgMfugOgEgMgKgIgZgIgNgMfs
f5gPf/gSfxgRfTgNgTgYfrgCgXf4grf6gWfufagXgJgEgogkf/gGgZgJfrgRfPgDgDfpgoe9gWgNf+gOfrgYe3gff5gifdgGgIgSgegWf8emfngMgWgQgggof/f6gAgAf9gEf0f/f/fugUfm
gYgTgQgMfKgSf+f9gUgQfegEgggRgzgUgZf0f6gDgYgGgVgWf5f+gNgCgFgVfwgHgRf2gofsgDgHgLgcgCgFf2gQgHf8flgXgrfygRf6gMgHfvgbgTgEgbgkgagJgQf/f7gBf5gOgKfQgZfk
gGf8gEgRgOgCgNfkgcfhfXgCgPgAgjf+gFgLgVgJgPgEgigXf7gDgFgAfLf6gOgGf9f7gEf0gAgugQgNgNgfgjgsf/glf/gAgAgIgYgLgFgEgWgXgOgXgcgjgSf2f3gKf4f+gEgRgMgJgbfE
f4gRf/gJgcgjgafef7fDe5f3gGgagcggf2gKgGgAgegHgUf4gTgIgYgIgAfygUgQgKgRgcfLgEgBgOgGgMgSgpg3gGfPfqgCgRgSgPgagQgNgGfggSgbghgHf+gHf8f4fygFfZgNgHgPgifF
gRf5gCf+fafnfPgDgAgIfnfqgefzgdgHgIfdf6gAgdgJgVgnfzfigDgIf7f3f/fvgFfGfxfRgGgAf0gJfmgUflgNgCgYfwf0gVgAglgRgYfxgHgFgmgJgVgWfOfsgKgFfzfvfofrgBfogHfR
gGgSfxfyfpgWfrgagBf6fof8gPf7gXgYf9fof+gNgfgSgRgSfuf4gYf1fygSfvf8gFfqgifqgGgVflf7f9gWf1gRf9fwfUf+gTf1gRgPgcgHf8gPgjf7gegkf2gAgLgDf3gJgIgMgHfYgPfk
gggXgHgNgNf8gEg6gVfhfpfpgTf+gCgbf7f0f4f7gHgCgRgPfKgLgPf5fSf/gMgDfzf+gXf0gYgPf9f4gEgegGfvgXfmfgf0gkf6gXgUgAf1gWgTgPf8ghgdgNgAgRgMfxf1gJgCf2gUgOfk
gigNf6f1fhgJgMffgXfXfxfrgEf9gQgggAf7gFf3gUgBgbgTf8f6gAf/fkf5fzgHgLfkgifXgHf2fxf2fygQgGfxgZfbfefzgRf7gZgMgAfwf5gPgaf6gYgTgEfygWf2f1f7gBfifsf4gkfg
gCgCgNf1f+gFgNf1gCf9gMgJf9f4fzgDgKf9gHgNgBgMgDf1gKf5gMf/f+gEf0gKgKgJgLf4f5f7f/f/gEgEf8f5f6f9gLf4gDf4gLgLfzf4gEgMgKgGgDgFgFf7gGf5gNf9gLf3f2gHgFgG
fyf9gIf+gJgJf4f+gBgAgIgJgAf4gOf5f/f1f/f5gKgEgMf7gEgGgJgAfyf0gEgCgJfyfzf+gDgLf3fyf9f/f7gBgOgHgHgIgOgKgBgLf3f0f3f9gGgKgKgMgFf/f8f+f1gAgEgNf3gJf4gB
f6gKgHgHgAf+gNgJgEgKf3gBf6gOf8gIfzf9f5gFf9f1gEf7gEf2gOgOgJf2f7f1f0f1gIf0gBf9gEf0fzgJgHgAgMgHgGf4f2gBf5f1f/f4gHf6gCgFgHgFf0gFgMgGf4gAf7gFf7gDf7gG
gKgFf9gHf7gLf2f5gHf7f+gBgDf+f0gAgDf2f3gAgDf2gGfzgLf1gGgJgNf4f7f2gEf8gGf0f4f+gJf3f3f0f5gEf7f2gJgJgCfzgDgFfyf9gNf3gFgIgNgMf3gIgCgDf4f/f3f8f0gMf0fy
gPgHgBf9f0gIf6gMgPfggdgHgngFgrgKgafwf+gNgIfpgBgOftf5gMf2f8fpgFflf9gDfyfugKgNf9fzf4gOfygMgPgCgJf4gBf6fegHgEfxgNgRgBgPf/f4fvfogKfrf0f1gHf7fpfyf+fd
gHgDflfpgEgLgbf3gcf9fyfzf0fmf2gKgIfygVgVgWgQgKf1fwf7gBf8fsf4gef1gHftf2gFgCgafqfwgBgIfqf8f+gUgAftgNftgHgTfxfxgUgUgHgJf3gOf3f6gEfnf4fmgCf7gHgJf3f5
gYf/f2fufygFgJgFgSfWf0f2gHgBgDgNgJgGgCgOgBgMf6gSfmgMgXf6gDfmgVf/gUfxf4gNgTf8ftf6gDgRf2gYgHgPf3fwgKf2gBgJgRgCgXgGgMgWgjgVgFf3f9gFf5f1gHf/gGf2gNgJ
gCgOfrf1fogJfwgMgQfpgHf1gNfof2gBgEf4f8gJf3gNgEf5gCfvgaf6f3f1gPf0f2fqgLfhgMf8fkf/fsgEgXf2gAfkfhflf0gIfsgFgbfzgOgGf1gMgUgaf9gRf7gDgBgEgYf/gIf9fffu
gOgHfsgFfigDfsgUgIgYgcf6f9fbgSgPghgWfqgHgFgmgOfqgPfofwgOflfrgHf9f2fvfhgBfxgOfrfxf0gFfqgCgJf3gTfpgafvgbgAgIf5ftgPgSgHgTgbf6ftgUgNf3fogWfuf3f/f3fn
gCgCf7fqf2gAgKgIgYfIgAf3gTf+f+gPgIgJf/gTgVf7f9gJfugHgVf6fdfvgVfmgDf3f+f+gLgMf4fsf1gUgFgZgQgBgLf0gIfwf4gHgNf4f7gDf3gTf7gGftftgWf0f/f3gPfxf5fegLfk
gMgSf0f3frgOgFgigMf/f2fzgXf9gIgWf7f4f8gNf3gFgRf3gDfqgTgBfvfugTfuf0fxf9f+gQf+fcfofvgKfvgIgPgXfsf5gDf7gegWgIf1gMgdfvgQf6gFfxf6gWf9ftfogRgAf5gHfvgC
gRgPf3gAf8gJfngTgKgOfwfof5f4gMgOgefzgXf3fqfzgagFf9fkgRfzfyfvgMfof9fpgNfqf+gEf8f1ftgkfdgcgNftgPfqgEgAfsgRfuf2gcgSgVgYgEgCfggRgdfvf0fif+f1flf7gIf6
gAgPf8fxf0gLf1gTgBf4gHf0gQfjf3gXf5gCgRf+gTgLgPf1fof4gMfzgDf1gXfufyf3gLf8gFgGf8fyf0gUf4gZgNfzgLf7gQf3ftgDgMgGgDgMgDf2gDgZftfygUfvftfwgMfufufqftfr
gTgSfxfrfvgJf4gPgNgHf7frgLfvgJgOgYf+f9gPgGgHf/f0f1f5gNf1fzf2gQfufpf2f9gAgNgcfufvf6gAgAgNgcgAgcf9gYf+gJgLgSf4gpgOgDgUgPgegIflgdgCfmfxgVf2f8f+fof2
f+gcflf0fhgffugmgNf+frfqgYf4fzgNgHgEgQgNgdgGgNf+gMgHgXgIfxf2gcfyf2gdgJgHgJgff2fqfrgTgCgMgSf6gEfsgSf2fygUgLf1fzgMf2gMgEgbfof0gSf/f8fzgRfzf6fwf3f1
f+gJfnfkfwf7f9gUgVgKfxf2gMf1gCgPgZgCgFgMf9gMf9fuf/f3gNgGf0fzgUf9fagbf0fugDgKfyfwf4gcf6gHgPgVgVf3f7fqgBgBf+f5fogKgHgRgUf5f7fcgOf7f3f0gYf7f4ftf0ft
gGgKf6f0flgPfhgUgLf7ftf2gUf5gWgTgJf+gIgZgFgOf3gZf+f8gMf4fpf1gKfjf3fygQgOghgYf2fxfygQfrgWgTgDgGfxgMgBgTf8gigCgXgUgXgPgSgUf5gOgIgFgBf6gYgBgGfrgCf4
gQgWfzfxfxgcgXgRgJgLfqfygMfsgSgagKf9f7f6gSgNgGgafpfvgLf3f8fugefxf6fygDgEgIgmf2gAf4gGgBgXgIgJgQfvgYf/gRgMgYgAgPgCfugMgKgMf3frgBf2fUfugPfyfpf8gHf9
gSgPfyfzfwgAgZgTgQgNf+f2gSf+gFgVgWfuf1gUgWgRgLgDf+f+gPf/fbf4gPf5fwf2gGgNgDgUfzfmf1gDgSgegJgCf2fxgefygSgOgYgFgKgGf4gCgRgBf3flfwfxgDfogOfrgEf8f+gA
gVgbf8f4gEgQgLf1gOfcgAfngJf7f/gWfnf5gJgNgZggf7gRf1gMgSf5fof+gMfhf9f1gTf0gPgIfvf2fygDf9gUgSfzf4f0gefsfvgTgff7gBgKf6gaggfvfsf0f9fsf4f0gJf+f0gAf+gQ
gNgSf2fjgAgMfxgIgDgVgUfygTfhgLghgOfngWgAgJfvgEgSf1f1gRf1f5fjgPfsfzf/f6gSgHgTf0f1fwgTgXgWgPgAfwfzgVgLgNgOgdf0gRgFf7gNgAgIf0gCgEf1fpf2gIgBfsgCgLgT
gTgOfxgAf4gTgCgFgQgcf5gOgQfggMgBgXgFf/gGgIgagXgWf4fvgGf2fgflggfrgIf+gJgRgEgUfofvfwgVgEgFgSf6fvfvgRfogVgYgTfwf/gNgfgBgFfxf3f5f9fzfxfqgAfpf2f6f6gM
gNf1fkf8f9gYgVgYgKgkgIfngRf2gJgLgPgDf+gJgAgLgCgcfrgCgRf4f4f1gZf4f+f6gMgOf6f8gHf2fggsgSf6gOfrf/f9gLfTgLgOgkfigPgHgMgOgKf4fzf1gPgAftf1gFfwfbfwgMgU
gPgJf4f4f7gJgUgIgJgYf+fygMf5gMgUgPf1gHgPf1gIgGgZgDfzgMf/fgf2gUf3fxfuf2gIgHgVfpf3fYgXgggGgUfugRf+gUgRf5gkghfrfugfgKgEgMf9gHfggQgEgKgMgOfmfxf9figS
gTgYgJgZf/gmgBgQgkgEf+f+gBfpf3gYgQfwgMgLfwgOgjgVf+f6gJf1f+fzgDf2fyfsf4gCf9grgBf4f8gXgBgbgRgOgHftgef0gDgVgNgFf8gif+gXf4gKf8flgQgIf8fkgpf8fqf7f9gX
gVgOf6fqf3f+gNgpgTf8gKgFgIf2gNgggSf9gYgRgCgDgRgUfoftgNfwf0fbfyf8f0gMgUgSgMgCgNfcfzgLgXgUgWf/f7f/gXfsgHgGgbgPgVgTgTgSgHgJfqfugTfrf7f2gdfef4f/gPgZ
gSgUf9gDfZgPgKgGgOgFgTf4gYfvf7gAgaflgFgSgBgKgDgEfvgHgcf0gAf1gQfhfmfngbgNf8gRftfjf9gJgMgDgJgFgAfggkfwgHgWgGf6gRgNgNgTgQgUftgFgDgIgEf3gdfnf+fkgPgK
gUgafyftf1gJgEgLgigRf7fxgMfygCgQgaf+gOgafyf9fwgJfqf4f6f4f/flgVf/fif0f1gXgmgLf3fqftgNgUf9gRf9f7f+gSgEf7gmggf0gGgOgFgWf3gMgCf1gJgOgMgJgXgEfofxgDgT
gTgOf8gGflgYfkgegNf3gEf/gMfwgJgNgYf0gBgdgIgYgaf0f5gMgLgBf4figHf5f3fvgLgPgagWf6gFgBgQfsgHgHfpgrgGgPfmgBgVf/gBf1gKgfgdgUgBgJf7gBfyfpfpgLgRf+fxgQf3
gEgLf3gMfzgEgYgEgTgjf8f2gWfcgEg0gHflf9gbgJgLfvfwfufkgAfyf0fZgYfjfpgCf/gngYgXfyf7fqgDgNgSgffnf+fdgEgFgggFgKf/f8gWgFgNgSgVfTgDgNf6fwf8gBfnfvf1gJgX
gLgYf8f/f6gcf+gMgHfhf3f6gMgKgdgPgDgAgIgagHgSgVgYgHfRgEgKf1fugVgAf5fxf8gMgLgDfvf/fpgSgdgBgUgWgGfyf8fxf1gXgOgCfzf7fxglfyf/f1f1gXfif9fpgdf1fwfqgXgR
gYgQgEftffgCf1gTggfiftf/gNfkgEgMf5flgVgmf9ghf/gKgCgHgQf8gDfqgXgogafrgCf5gJgIf4fxgMgRgKgbgggGgYfzgEf+gOgFf+gKgPgVgLgKftf5gJfXgqgUf6fugTgKfqfugDf4
gagKgDgCfvgKgVgQf9gAf4f7gZfigof+f/fxfjgEglgBgTgFfdfxgQf1gUf6gGgKf5f4f3gGgBgDfvf5figMgAgDgRf5f9gAfzgJgcf7gLfsgUgQgSgJgOgcfyf3gRf+f6gAgTgbf0ftgVf/
gGgSf/f/fhgcgTgKgXf/gLfngIgAgKgPgOf6gDgCgdgRgZgjgCgCgCgCfzftgLgKf5f2gBf9gJgNfrfsf4gXgNgHgMgTgEf3gWgKgTgHgrgVgHgBgFgZgAgTflgAgNgIftfzgPgAfsfzgSgQ
gCgXgMf5f1gOgPgWgbgIfff5f3frgGgLf6fyf1gXgJgYgFgLf9fzgDgJf6f+gTfpfrfmgKgNfvgPfzgCfzgPgQgDgTgigOgHgCgHgPgKglgMf+f5gKgZgdgRgNfvgVfrfzgEgJf9f5fpgQgG
gagTf0fsf3gJgGf/gAf2f3f8f+gBgcgUgHgEgRgEf8gOgRf0fxgEgPgVf2fdgPf8fxgBgMgBf+gGgEgDfof5f9fwgSgOgAfzgGgAgEgBgVgFfngFgBfzf+gMf8frfrf6gGfkgZf0ftfzgJgA
gPgEgAf2f2f+fkgmgVgPgNfdgof3fVgTgZgZf6gAgVgCgTgPgCf2gPftf1f4gWf+f6f3gYf4gFgHfdgKfjgjglf/gQflgIf/gPfzf6gLf9gEgDghgPgYgGf5fsfwgbfzf1frgYgCf9fxftgH
gLgVf3fqfsgbgBgQgSf8f6f8gWfpfzgHgIfkgPgWgAgSgBf1f6fqgLf1fxf+gJf6fjf7f0ftgPgAftf6f/gGfqgYgVftgSgDgQfqfsgSgXf4gVgIgMgTgEfjf/ftgOf9fpf6ghfrf6fdgBfx
gHgAgTfrf0gKfngJgfgCgPf9gLgLf5gXgMf8gVgMgFgqgWgVftfqgUf7f0fsgKfogEgQgFf7gPgLfqfyf4gFfxgbgKgDgAf3gDf5fzgIgRf7f/gRf9gNfygEfsf+gXfwf7f5gZfufigDgTf2
gagQfyfof8gMf3gDgUflgDf0gTf9gGgUgif4fsggftf1gAgZgDf8gWf6frf6gHfvfpfogSgTf/gbf6f+fkgYgXgpgEfGgAfsgTgJgEgxgkf7gUgcgbgRgSf5fqf7gFfsf+gMgHf9fpf3fnf4
gUgSfugEfwgKfvgFgfgGf5f4gVf2f8gkgIgAgBgmgRgaf7f/f8fggnfqfnf6gKfkgBf2f9fogNf7fufrf1gWgMgQgNf4gCfzgggBgOgKgHfugEgfgBgbfjgIf1fogCfrf6ftgSf0frfxgDf7
gQgKflflgHghfyf/gOf7gaflgOftgGgagHf/gRgQgIgogMf0fmf8gIf8gKfsgPftfof2f0fxgUgUf1fpfrgLgEgKgSf0gLf6gMfwgMgXgOf1gIgXgOgTf7f6fqfygZf2fqf4gLfwfyf4gGf5
gKgIfzfuf4gJfsgRgSgTf+f8f/fvf7gXgNf8gXgSf+gEgGf7f1f6gJfwf9f0gQfvfzgEgCfzgKgXf6f2f1gdgDgOgTgEgUf7gIfqgGgQgGffgEgLgBgbf3f2f2fngVfvf0flgLfufrf3gSf0
gSgcfrfsftgFf4gTgUf4f2f2gIf0f6gSgNf7gJgJf7gJf+gLf4fugEf5f9fxgKfxfrf4f0f8gPf6f7f0fpgZf3gMgmgKgGgGgRgAflgPgVgKf6gXfkgCgAgDgFfigef3fqfxgNf1figGgcgL
gBgMf2fzfkgkf8gOgIftf5fzgagCf3gJgFf1f/gUgBgOf+f6f0f3gafwf5fygXgEfvf3gKfzgbgFf7ftgAgGgPgKggfvgGf/gTfufsgTf/gWgIgWgegRgIgMflgCgIfmgBfygTfkgBfWgHgN
gMgYfofcf0gJgHgBgNgUgHfngXfvgHgKgMf0gOgPgQgZfqgBfvgIgIf7f0fsgLf1f1fugAgEgVgLftfrf2gNgDgPgNf3gIfugHf1f9gIgOf7gNgJgBgTgYgCf2f6gMf0fqfxgWfxfqf2f+f5
gIgff5f8fygTf7gOgNgYgCf8gQfvgJgVf+f5gCgRgJgUgLfvfrfygRfuf1f6gTf5fyfogWgBgkgTfkf7f1gDf8gLgMf2gUf1gFf+gAgfgSf5gTgRfvgMgGgIf5fygKfzfuf5ghfxfxgJf3fx
gZgJf8fufsgZgJgCgCgAgKftgEfpfvgZghfgf7gEgUgRfsgRgAfqgLf2f6fwgZf8fuf0fsgFgOgOfufyfwgdgGgWgKgMgJfWgOfyf4gfgIf9gLgOf5gGf0gMf2gBgNftf1f3gOfvfqftf1f8
gPgZfyfqgBgTfZgggNgIgqgOgkfsgJgMglgAgPglgNghgFgQfwgPgTf+f+f1gLfmf6fggPgKgVgYf7fyfrgVgCgkgTgGgGfugcfngTgLgJf+gMgmf7gef6gTf0fygLgNf6f2gJf0fmfogFf0
gTgMf7f5fugKgCgZgVgLf+f+gNfugGgUgVgCgEgFgRgcf/gAf+f8gOf4frftgFgCfvgAgEgLgTgLf1fvfngJgSgFgPgKf1f/gJfugIghgGgBf/gPgEgGgJgSfkgDgMf6f3f1gMfmf4flgTgN
gQgKftf2f3gHgOgQgfgHgLfwgIf4gFgUgXf9f8gLgNgNgFgOfyfngHf4ftf8gMfyf1fxf+gIgOgMf0fwf8gVgFgFgYf9f5fogTf9gFgSgFf5gSgKgNgegCgNfjfxgHfqfyfwgaf0gAfjgBf6
gegOf1f3ftgCgNgLgagEgRfogNfwf9gYgSf8gOgUf+gEf7gMf0fvgFf+fqfrgXgDgMf0f/flf8gJfvf2fzgsgPgfgkfsgSfygKgBgBgKgQf5gHgPgOgagef/fqfvgjgSfgf3gJf+fvgcfhgX
gYgMfvfvf0gHgQgOgbgHgPgHgOfrgPgcgDfxgOgNgDggftgTf5fsf/f9f4fxgQgLffgCgEgKgagXf5f0f3gSgFgagHgMgTf0gOgIgGgKghf0gcgJf3gKgAgWf1f1gRfzgAf0gFfsfzf2gOgJ
gIgGfvf3fmgagXgGgVf7fpf6gff3fvgCgPfngJgTgMgWgEgHf8fzgTfzfufjgIgBf0fpgZf+gRgZfwgAfygUgXgOgIgCf8fqgUfmgEgTgPf/gOgXgEgHgKf/fugBgNf6f/gFgLfyfafmgSgA
gTgIftf3f1gZgVgYgUgUgTf8gSf+gHgNgLfpgHgHgPgOgZgafof7gKf1f5f4gYfrf7fxgJgCgLgRf3f1f+gFgUgRgKgAfyfngVf+f3gXgaf/gLgZgCgOgTgFfnf3gKf3f5fsgTf1gLf0gIfr
gQgfgEfwf8gOghgZgQgIgDf7gff4f9gSgCf2gMgcgegZgMf/fvf2gOf8fqgAgMf4f5fif9gHgdgFfzf4f3gHgNgcgef/gHfzgUf8f1gUgegIgIgmfzgVgFgAgKfogFf2f+f3gPf9f/f2gBgF
gLgPf8f/f+gbfggOgLgNgGf4gFfvf+gEgaftgJgIgOgIfyf7fxfugdf0f0fxgIf8fqgGgggDgYgKgNfjf+gLgigCgUf7f/fqgYfxgCgagGgCgTgQgJgZgJgKf4fYgKfyfrfYgIfzf5fjgCfv
gTgJf7fwgHgAgKgZgQf1gJgFgOfqfygfgjfxgUgWgcgbgQgafvfwgSfvfvfygTf8f1ftf0f4gEgYf1fufngpgNgbgNfwgafqgTf0f/gUgIftghgFgMgVgDgLfkf5gUfrf6fzgXf1gNfqgPgG
gcghfyfzf3gdgFgAgQgQgQf1f8flfvgLgUfzgPgEgaf6gAgEfjf7gWf6f9fsgIfafogHgUf8gjgTfqfefrgGf9gPgbfyf8fogQf3f1gTgCgAgLgWgGghgPf+fmfqgJfxfpfjgFf6fmgFgbgU
gXgNfvfjfigRf8gMgZfzgBfZf/f1gJgOf6f5f+gOf/gFgTgFfvf0gLf+f1ftgdf7f6fUgOf6f6gRfsf1fagQgZgTghf3gFfvgOgOf5gZgafqgRgSgWgNf+gFf/f2gJf3f5gMgWgDf7fcgFf8
gSgPfvfngDgNf5gCgAgMgNgGggf4gqgCgNf+f7gOgKgNf4gTf8f/gofqfuf5gBgDgGf0gNf6ghgSfxfrgAgKf1gEgXgJfvgHgVfigQgRghgLgEgEgGf/gAgHfrf4gUf7f5fuf8f5f2f+gDf/
gbgLf8f1f+gPfugHgRf+gVgBgKfgf/gegRgIgHgQgIgXfsgef+fjgJgNfvfrgXfqgBf/gFf3gbgRfuf/fvgQgbgRgjf7f/gBgFfwf3f5gTfsgKgIgKgMf9gMf9f6gLfwf1f2gkfjf3f0f+f6
gIgVgHf8fwgVgFgUgVgCf6f2ghf6fugLgdf+gIgKgRgKgOgDftf7gTfqfxf4gDfsgAfUgWgFgVgdfyfzf4gjgIgZgPfxgCfugDfqgDgSgdgOgcgTf8gnf8gGf9gBgQgKf9gFgaftgBgDgHgF
gVgKfrgAfugHgUgkgagIf4f+gafmgKgPgBf3f8gEgJgjgPgBf0fzgAfyf4fwgff0fxf1gIgAgPgJf9fofpgAgcgOgLgFfvfzgJf1f4gMgifpgQgSgagPgYgAfzfvgZgAfzf3gMfpgIfxfpgN
gHgcfyf3f0gNgEgcgVf1fsf/gXgDgkgVf/fygHgKf8gIf6gNfmfygTf2f2fsghfqf0frgQgFgLgPf+f3fuf+f+gVgagGfwgPgrffgPgpgUgAgVgNgJf/gHgUf0fwgYf1f6f3gRfzftf6f4gO
f7gDf1gEfygJgZgTgLgKf4f7gifzgDgJgYfwgAgCgNgDgUgSflfrgJgAf0gEgGgGgAfegDfWgMgFgRf7f9gSf8gDgPf3f8f4gQf/gagTgOfmgDgRgHgMgQgafkfygKfpfwfqgff/f6f/gIf1
gWgUfmfzfxgQf7gFgmgHgLgEgMfwgKgTgIf8gMgRgLgegSgDfxfugJfugCfegmf1gWgDgQfygNgafwfnfggagQfnf+f/fsfqf0f/gIgOf7f7gEf8f7gPgHgRgDfpf0f5gEfxgNf2fxf6gXe1
gPgJgQf9fzgTgOgBgRgDf4flf3f8f5gSgjf9gWf+f9gQgGgBf/f7gGf7gBfzgZfwfjftgMgDgHgAgIf4f7gUgtf2gEgSfugAgOf4gLghgQf9gIgMf1gaf7f/gDgMgRfxgDfggPfzfufxgLf/
gTgafvf0flgTfogJgkf7fxflgRfkgKgPf0fsf7gJgFgUgcgPfbf5gJfpfwftgDgAfdfygSfUgKf/f0f2fngaf0gigcgcfhfjgbf1gOgLgKfmf8gNgKf8gbf+fsf0gVfmftfqf5f9fvf4gQfV
gDgSfzfsfkgRf8gZgMgBfmfngOftgWgOgXfngFgOf/gHgEgZfofygRfpftfsgcfxfofhgYfZgIgXftfufsgPf/gRgLgLflfegafwgQgagZfqgIgSgMgVgPgSftfigMfwfmf6gQf1fufof4fY
gSgafmfpfngKgDgLgWfwfvfogcfygGgSgUfkgCgIf+gZf/gcfyf6gIfvfjf0gRfqf0fwf+fSgVgOfnfxfvgPgIgYgagFfnflgUftgMgOgTfxgDgPgVgMgDgRfsgEgHf3fufpgZfwf8f1f0fW
f1gSf5fwfngPgHgXgif7f4f1gOf0glgQgKfrgLgKgjgGgXgRfefrgJfjf4f1gZfrfofsf2fLgSgCfqflfXgWgAgYgLgAf+gEgSfpgagUgRf8gKgHgSgVf+gFfrflgOfqfgfpgUftf0f5fxey
gdglfof/fqgKfggegNfvf8fvgPfugYgZf5fvgbf1gJgWgZgkf3f/gTfmfyf0gPfrfofzgafdgUgQfufxfugFfqgegWf7f2f1gagCglgRgZf7gLgIgdgFghggftf1gRfofogDgefzf4fugQfO
gIgUfyfpfpgEf0ghgOgIfrf8gefzgGf/gIf4gngZgRgUgPgQf/f6gZfgfuf0gDfyftfigCfWgdgKfjfpfsgXf+gPgPgIfnfygUffgTgVgdf0gfgKgUgAgagbf7fqgMf7fxf2gTf0fxfgf/fc
gZgVfpfwfvgNf7gQgMfofrfugXf0gVgVgYfogSgIgLgPgYgff9f5gMfwfuftgHf8f4fsf7fJgDgQfqf8fvgUgEgWgnf9frfygOfsgJgIgTf2gXgcgVgbgfgbf6fygMf7fkfzgSfsf3ftf3fd
gQgMfyf6fqgPgFgKgOgGgMfvgLf1gZgUf/f3gRgggWgigXgafuf5gMfqf3f+gJf1f2fjfyfWgIgEf4fxf6gMgHgRgKgJgLf9gXgAgwgdgTf5gHgYgsgXgIgUgCfugHf0fufjgVfjf1f0gAe9
gPgWfxf3f0gKftgLgZf+fkgDgxfqgZgWgRfggKgogjf1gZgjfpf9gOf6fyfsf6gCfsfygVfegGgVfsf5flgIgLgXgmgdfofvgkgEglgYgTfzgfgKgrgAgNgZf0gNgYf1fxfzgdgLftfngbfl
gegdftf4fYgLf1gggSgVfnfygif6gbgcgTfzgTgMgJgBgUgRf2fxgGf4fyf3gTgCfqf+f4fsgfgIfvfvf3gEgPgcgTgXfpfrgRfugngcgOfmgUgHgggMgagYfufzgKfwfqfwgcgBfrfxfxfh
glgkfqfyfsgTgQgfgcfxfbfrgfftgSgQg2flgIgMgYgVgSgbflf7gDf4f0fxgOf4f0fpgLfkgngEfyf8f8gZghgNgTf8flfvgef4gPgmgYfkgfghf7gGgigSf3fqgOfwfxgAgkf0ftfmf7fe
gJgPf4f3f8gegjgUgTf9fiftgbf/gEgJgjgBgJgVgIgdgbgJf2f5gMfvf3f3gif8f/fpgCfTgTgVf9fyfhgegagngkf3ftfogFf6gPgbgYfvgUgNgXgdgGgKf3fygSf1fwf4gFgBf1fvgTfY
gQgLfwf5fkgjfpgbgPf6fTfugXfogrgKgjfkf9gEgWgOgfgLgAf9gNgDf9ftgsfngOf4gPf2gRghf/f4f8gWfpgXgIgNfmfngSf5gjgegff+gSgXgcgogJgcfpf4gUfufsf6gUftfufwgIfj
gNgTf2f2ftgKfqgcgFgEfjfygXf5gTgGgefkgDgUgPgVgNgafuf1gdfygIfzgXf4fvfVgGfggdgTf3f8f9gNgAgHgRgOf8fsgvf5gUgBglf3gHgQgfgLgZgUf3gBgPf5fmf3ggf2ftftgMfl
gUgffyf6fpghgXf+gdgUf0fugbf+gDgTgLfvgRgHgXgngYgif/fkgHftftfwgnfxf0flgAfZgPgvf7f2f3gffwgkgGgDfqfsgngCgggagafvgRgagbgCgRgXf1gAf+f2gBf8glfwfxf/f8fa
gWgffof4fqgQf3gZgOf+fifvgvgKgPgMggf8gbgQgXgWgLgLf4gDgcftfnf3gZf5fxfqgHfdgFgRf2f4fwgGgUgsgBgMfbgEgYfzgqgPgqfygRgSgdgVgWghgAftgifygBf2gQf7f0f4gGfY
gPgof3f2fzgfgcgRgVgIf9frgifigfgbgff6gDglgTgPgkgdf7f0ghf7f7f9gjfyf+f5ghfbgUgXfzfufdgPf2gdgWgEftfwgOf1gVgpgJfvgNgYgegZgjghfnfwgafsf3f/gPf1fuf8gSfn
gdgIf3f4f0gKf8gSghgEf0f1gdfjgdgHgTfwgTgOgRgSgXghfvf7gffof6fogVfzf9frgAfrgHgUfofnf8gDf+gXgFgPfyf0gff/gUgcggftgZgagOgUgdgRfvf0gRfofyfxgMfof7fvgcfZ
gKgMfxf2fygdgLgsgKf8f5fqgTf6gXgZgSfwgXgGgJgVgKgcfcf3gZf4f9gIgefnfjf2gEfVgbgHfrfsf7gQgVgHgWgFf9f1gaf2gWgYgagAgZgUgbgOgKgVfwgMgTfygCf1gZf1f8fwgEfd
gogNfufof7gRgXgBgSgLf6flgWgFgPgGgUf0gSgRgZgSgYgWftgIf+fzfwfygYf0fwgDgHfigSgKf5f2f+gWgZgigQgUf9f+gWftgVgNgNfwgWgRgzgZgUgFfyf2ghf1f4gBgWf1f6fmgSfe
gLgRgBfufugUgKgggcgTfzf4gKfugRgQgefqgRgKgggZgWgXfsfxgTfygHfugWf1fvfvgUfSgeghf4fwfzgZgGgtgVgLfufpgUf+gcglgRftgNgQgWgSgTgQfofsgagCf6fxgFf3fnfwgOfa
gTgYfxfvfugAgAgtgHgCfrfogLfugegZghgMgSgegUgbgfgPfnfzggf/fvf2gRf5fufogEfqgRgffofwfzgSgKgngYgFf4f5gLf4gbgRgPfwgKgVgNgYgfgIf8fygffzfvfvgNfufxfrgPfj
gZgcfqfqfxgSf+gQgUgcf4fcgKfpgYgPgZgLgagbgWgNgZgbfnf2gOf3f+fqgUfkf3ftgNfegKgRf8ftfwgMgSgagMgZf3f8f/ftgJgRgSf2gCgkgZgYgQgbf4f+gXfwf0fvgff/gDfigUff
gjgWfkfjfigUf6gngcgKf9fkgPfzgVgkgdgTgIgVgTgRgTgSfnf4gafofpf5gSfqfwfogLfdgKgdf3fvfsghgLgfgIgWgAfzgagFgXgdgOfxgagMgggMgOgPf4fhgGf9frffgVf+f9fggPfW
gbgPf5fvfrgbgFgagVgafefngNfugtgRgofkghgHghgVgZgefegBgGfygGfpf9f1ftf3gRflgOgWftfxf1gYf4gjgVf4fwfpgUfigfgigdfygKgdgagPgXgeftfrgVf2fvf5gNf1f2f2gTfe
gFgHfkfifkgdgEgigigHf1fkgdfngNgRgSfwgOgagUgPgVggflf0gff1gGf9gVfwfvfqgWftgRgYfrf0fvgQgJgrgUgHfufwgZfmgOgjgafugUgagPgeghgXfvfogSf4f3frgcfZf4fqgMfj
gMggfzfkftgVgRgVgbgdf3fdgQfqgRghgcfvgOgRgGgfgUgNf0flgKfmf8gHgZfdf/f5gMfwgKgUfqf1f3gOgDgngOf3flfzggflgMgugYfzgJgYgTgHgegQfqfkgef1fzffgbfifuf4gVfl
gUgcfbftfbgUgVgUgNgOfmf1ghgAgPgagGf1gLgMgcgVgagbfpfsgIf7f+fegafkf2f6gcfmgMgAf4fhfugYgLgXgggRfzfvgffugbgTgif4gcgcgegKgTggfrf/gFfzgFfngUf7fsf6gZfJ
gDgMf9f1fmgQf5gegSgff9f9gLfkgSglgbf4gTgmgZgXgVghfjfpgcfzf0f5f/f3fvf/gfflgRgTfofnf6gSgDgYgkgOf9gCgdf6gIgTgLfygMgYgHgQgbghfvfegJfzfifqgOflfpf1gOfj
gUgPfqfkftgMgFgMgRgOfzfrgOf5gNgQgWfrgIgjgGgSgagTfeftgNfpf7f7gffhfofhgLfvgUgafgfwfrgPgDgUgUgOflf+gIf0gXgHgXfqgNgVf+gegdgPfjfmgQf4fufngff3fufpgFfe
gGgKfnf7fugXgWgNgQgFfvfzgXf8gRgbggfpgWgLgUgOgTgPfsfmgYf4fyfvgaflfqfrgJfogPgOfmfYfhgHgQgLgRgQfsf2gXgDgQgJgPfmgVgRgWgbgXgXf6f5ggf0fwffgYfrf+f5gFfh
gegef3fxfbgYgIgmgQfwf7fjgfftgSgTgZgQgcgRgUgGgOgRfwfwgbfxfnfogYfsfuf1gEfagbgCfvf3fjgigPgVgZfif9f9gmfvgWgSgGf5gIgTgOgYgkgTgEf7gdftf9fggPfiflfof+fV
gngOfqfefkg3gEgqgWf2f5fXgxfogLgvgCfJgYgzgGgqgNggfSfigbfVfLfPgafefhfSgUfigjgmfhfxfZgggPgzgyfsfvfjgffcf+g3gYfkgeg4gTgTgNgNfffzgofIfnfkgdgAfMfYgefB
grgdfkfwfHgmgLgigcgogBftgafdgVgfgvffgtgZgPgpgVgefOfmgifNfIfUgpfefaffgbfMgzgbfYfNfYgigEgUgigAfnfMgfflf6ghgYfegigqgCgqgQgbfDfegWfNfZfhgjfefZfVgSe+
gfgifOfUfAgff/gjglfsfufYgafRgXgpgkfegQgngPgngDgffgfVgefnfLfigyfZfdfbgMe3glgqfifdfTgVgjgwgYgDfcfngafngOgpgifSgogXglgjgngifvfUgjfgfafpgjfPfMfagTfA
gqgUfbfpfRgpf9g8gif7gafegafif1gugwfPgqgugogbgSgKflfugSfSfVflgjfhfrfvgXfJgVgffafzfWgwgEgdgkgGf4figVfngkgogZfogkgjgogagZgFfcfXgqfOfmfZgsfQf1fYf5fP
gMggfPfrfRghf7gigugFfpfjgefYf7g4gefjgTgMgHgrgZgZfQfrgkfWfEfigjfjfVfigufPgegqfdfdfnghgfg7gKgCf4fhgffjgNgfgee8gigtggghgYgefLfngTewfMfbgpfSfgfKgifU
gmggfhfdfPgrgRgvgbgGfpfugqfmgageghfYgkgkgBgjgPgOfIfkghfQfWfZgwfjfXfcgae+gfghfhfhfcg4gEgogif+f4fUguffgdglgjfVgcgdgbgigRgifgfhgifUfRfkgofhfRfUgcfA
gngpfnfWfOgsgOgogjgHflfogcfggMgeglfVgXgcgcgfgegffnfOgYfjfefggufmfYfggHe4gngwfWfVe8g4gRgngmgAfjfigkfagTgfgofYgUgvf/gbgTgZfZfSgZfWfaffgtfffTfegZeu
gogsf5frfhg2gLguglgzfwfQghf2gkgWgpflgkgogTgwhCgQf4fqgjfUfVfZghfhfifxgQe9gcgZfofofVgegigegRgefqfPgrfTgKhEg1figjgVgPgWgigPfkffgkfhfofnhBfKfXfvgIfg
gbgifZfofugbgKgmgSgafkfVgnfYgZhEghfTgSgigQgegogqfpfagjfXfBfig4fkfRfJg3evgfgbfSfXfdgrgFgggrgVfkfngcfRgdgzgpfPgggPgJg8gTgafSfZgTfefUfTglfefLfdgre2
gZgafhfYfegzgAgrgngOfVfogofrgKgegqfQgcgZgfgfgOgnfkfjgrfhfffXgkfUfhfbghfTghgpfSfffSgggbgcgZgEfufng/fcgqgsggfcgRgVgdgogigTfZfngifgfofgggfcfZfegJe8
gggffWfifXgugWgcgkgSfofVgxfcgfgwgRfHgfgdgLgngigqfdfmgmfXfafpggfZfffRgUfEgYghfCfke+gggZgSgUfqfbfVg2fZgQgcgtfQgegtghgigfgafcfSgpfafifggpfafOfsgVe8
gvglfcfqfFgPgrg3gsgCfqfPg5fQgSghglfJgTgigUgrgSgofifmgifdfofZgsfifWfagOfAg1gqfVfOfEgfgdgRgkgFfhfZgqfegQgngefcghgdgtghgqgNfzfbghfpfkfXguflfefbf+ey
gvgnfcfffVgjgEggghf4fufng1fWgVg1gyfggdgUgRgSgggvfZfYgbfWfXfWgofefLfPgRe+gpgsfFfoffg0gPgnghgCfQfugsflgogegqfhgQgugKgYgJgee+ftgffOfjfYgnfofhfUgoe+
gTgafTfkfcgjgHgogkgHflfdgbfagsgugpe5grgZgWgvgcgpfkfegTfhflfggufYfgfNgme3gfg1fofefigjgLgmgmgXfTfjgpflgjglgxfOgjglgSgbgegnfNfqggfifLfggefsflfRgJfA
gngjfhfxfOgpgcgigjgZfPfrguffgRgegkfPgTgegagighgafefUgmfhfTfXghfafWfXgXfBgvghfffjfagxgwgggrgMfyflgrfigjggg0fYgcghgQghgegjfqfegnftfXfYgnfpfaftgde4
gegafufvfcgogjgeg0gCfkfTgefhf7gdgtfWgWgggygogogpfdfugefdfXfVgwfUfhfLgUefgTgkfifTfLgqgQgpgigBfofLgufxgKgqggfbgPgsgrgrg4gRfUfzgkfZfXfsgqfkfffUgLfA
gSgdflfdfZgvgEgwgtgOfhfogjfZgZgkgcfTgZgngNg1gXghfnfYgsfHfQfogmfjfQfngre1gZgafhfcfdgWfvgKg3gYfnfrgzfZghgbgwfagSgkgbgLgZg0fcfUgOfhfnfWgqfafgfDgWfE
ghgsfnfgflgagGgygmgEfhffglfSglgwgbfagYgagQgcgcgsfVfbgYfOfGfVgxfZfUfbgPe8gkgbfHfifegugjg3glgifgfXgaffglgagre+gqgXgZgXgWgbfDfvgKfmfWfkgjfpfYfWgce7
gXgsfbfhfagZgjgXgfgTfIfXggfogYgbglfjgnglgIglgggofYfYgYfLfqfTgqfVfpfMgffFgAgefefSe5gxgogwgVgSfVfSgjfhgLgjgYe6gggtgWgkgkgRf+fhggfMfqflghfofXfhf5e1
gOgOflfXfPgegkgFgigTfjfTg2fogNgugVfQgtgkgbghgigWfSfwglfRfbfrgpfVfXfbgKe/gkgQfcfZfhgmgkgggfgHfpfggafigXgegie4gbgygSgrgigXfXfogYfIfkfVgnfZfWfYgOez
gtgXflfSfugqgOgbgrf4f5fzgYfZgQgvgYfWgigigggQf2ggfmfegjfMfbfWg1f0f5fjgZfFgZgsfrfafegsgbgqgogXfXfQgifngigkgsfXf8geghgPgFgrfefggofgfPfcgofnfVfggUfD
gggefbfzfmglgDgkgWgefkfhgrflgSgYgjf0geggglgngKgzfgfjgTfUfAfFgufefhfngNfZgegrfZfIfQgcgYgpggf6fRfUglfigfgrgpfMgigbgZgagcgefQfxgbfTfffigwfMfofggEe6
gXgdfNfee+gkgPgegqgVfZfpggfsgpgkgifKgtgtgWgcgmgyfcfoghfVfkfbgtfWfnfOgRfFgTgjfgfqe4gugPg0gvgNfQfagofngfgigrfMgdgigegmgdgIfHfegifZfjfhgyfffme5gOfN
gBglfEfOfPgmgPglgafqfLfmgpfrgGg0gtfKgggngmgdgsgTflfdgPfKfofigufYfbe4gNfAgRgmfSfle7gtgZgRgqgUf7fdgsfegFgmgwfhgPgqgNgjgzgPfMfZgtfPftfkgqfFfqfFf2fa
gpgifgfifkgtgLgpgigJfNfngff4gvgdgffxgYgjgZggfxgvfYflghfRfTfNgrfFfJfNgie/gYgZfPfrfvghgTgbg5gGfbfggffYgigugafWgIgsgYgLf2g3fTfagafTfdfjggfRfqflgVe1
gmgpftfXfQgigog2gogOfvfegwfogeg2gofYgHgngIgagBggfafLgSfWfrfOgjfgfefogQexgagtfCfUfagggQg9glgNfYf5gtfrgngfgdfngcgogegVghggfjfhgUfifNfYgbfxfdfPgbfS
gYgdfofQfUgrgZg3gcgjfjffgifjghgqgYe/gugbgXgYgqgnfffrgLfVfkfTgkfhfKfOgefCgRgZfRfMeugagqgng8gKfQfLgrfXgQgZgcfFglgegdglgVgMfCfkgPe7fyffglfxfCe+gbe4
gmghe+fre2gQgzg2gaghe1fUhCftf3gjgwfMgbgpgOgugdgMfHfwgRfrfzfNgtfNfefGgUemgRgmfkfne9gxgigVg+gLfTfegNfbgJgggvfVgdgzgdgmgSgWfHfogcfgfhfpglfmfgfMgGfX
ghgefSfYfSgmfyg9gagcfufag4frgRgXgsfggggrgogSgUgnfge+gifHfifngWfNfIfvgMe0gmghfRfIfdgdgOg2gbf4fiftghfugTgYg0fbgagrgfgsgjgnfDfPgpfffnfhgnfee1fbgPfF
ghgWfzfZfJgdgQgqgdgUf4fdgZfdgNgjg3fQgwgYgSgigYgjfSfYgfezfVfSglfXfffSf5eygWgdfTfhfdghgSgpgpgRfofmgPfbgWgegif0gIgjgfgrgZgkfUfOgbfWfIfSgkfyfxfpgEei
ghgrfWfGfOgkgdgvgigIf5fvgofygogqgle6gjgZgQgbgVgne8fugefJftfbgtfsfjfagdesgfgafZfMeygXgVgggbgUfHfpgXfegTgngofegXgYgkgWgWggfAftgle5flfSg1fXfgfVgPfD
gegdfcfhfWgagbg7gqgLfsfFgXftgVgYgmfcghgZgcgigfgke3fqgle+fzfNgdfVf5fNgre7gCgtfsfneqgvgrhGgif2fLfkgNfbgRgggpeugsgbgggZgjgLfef0geexfffUgofYfUfPgGex
f7fkgGgfgQgMgagXgZf9gSgkfxgKgCgGgZf8gFgYgLgAf2f/f9gVfpf0gMgAgfgKf/gFf6gKgQgHgKgLgEgAgVf7gagIgNgRgGgHgOgTgcgBgMgNgJgLfmgBgGgFgBgBgUf+gMgJgQf3f6gd
gEgIgPgWf4gXgNgHgMgLgKgTgIgSgIgGgQgCgHgOgUgTf/gCgEgLgTgJgSgKgQgRgSgIf5gRf/gNf+gQgJgGf2gBgIf7gLgLgBgGgFgNf3gAf+gJgBgLgKgLgGgDgDf+gMf8gGgAgWf5gEgO
gAf/gQgUgUgJf8gHgTgNgDf+gKgEf/gMgMgCgHgDf7gXgEf1gVgVgJgRgegBgLgQgPf9f/gTgNgDgUgFgMgEgBgAf5f/gTgMgHgQgKgTgOgVgDgAfsgJgIgFgEfugQf7gOf5gQgagCgMgMf7
gHgNgRf+gMgFgPgCf/gAgCgHgNf/fvgZf4gNgCgHflgPgEgDgLf3gCgIf2gBgOgOgMgKgQgggNgPgTgNf/gggBgLgAf5gOgDgRf/fdgPgdgPgAgDf8f8f6f4gSgEgSf3f+gKf2gXgBgMf/gX
gEgSgbgAgOgNgigLgLgTgOgPf8gSgVgKgdghgFgCgYgSgPgIgNf+gEgAgVgPgNfzgTgCgEgOgKgJgQgKgDgVgPgIgKgOgXgQgEgCgRf+gVgTgNgPgSgQf1gJgPgWgPgVgPgBgIgSgNgHf0gU
gHgXgXgKgGgWgKgJgQgJgNgVgRgHgPgUgUgQgHgHgPgJgKgTgJgIf/gbgUgQgVgVgIgLfwgUgMf+gRgQgKgNf6gKgRgLgJgSgYgRgegSgLgQgKgUgRgSgWgMgMgRgDgVgNgHgBgSgXgNf3gK
gHgBgLgTgDgWf7gOgWgQgKgagFgRgPgUgGgMgKgDgSf/gYgGgYgMgEgPgNgVgEgTgUgNgNgFgGgZgYgNgZgGgAgAgEgNgPgWgNgNgPgXf+gCgEgQgFf6gGgEgRgGgEgPgJgPgRgRgZgSgVgV
gXgCgUgDgTghgAgCgNf6gRgLgWf3flgZgTgJgMgAfvgBgbgRgZgNgPgKgBgTgMgYgRgIgMgIgGgOgPgPgJgWgNgBgEgEgKf3gQgFfxgAgIgQgOgff6gCgef0gZgBgNgHgEgUgDgJgCgigMgs
gIf+gggIfxgMgRgWgTgjgHgSgBgWgYgIgSgTgcf5glgUgRf3gTgSgQgYgOgIgJgOgRgZf3gMgDf/gbgWgQgDgfgSgOf8gfgOgdgIgogWgbgYgKgEgcgQgQgdgDgQgQgfgigDgSgngcgNf4gP
f+gZgdgRgVgZgMgWgVgQgZgVgcgVgggTgGgRgBgRgNgPgggbgQglgDgggRgcgRgWgfgEgDgMgUgIgagZgOgjgGgPgTgFgZgQgHgZgdgVgNgTgFgNgVgRgZgfgcgYgJgYgWgWgFgUgWgYf+gL
gLgMgcgTgZgYf2gOghgZgSgbgPgMgjgFgNgLgFgVgOf+gdgYgTgPgLgagXgagKgTgRgOgYgMgGgQgUgRgZf/f3gIgXgNgZgYgXgZgbgTgWgLgegVgZgAgagbgUgMgSgUgMgRf/gUgXgPgYgF
gegXgHgNgSgFf7gNgPgIgMgggQgQgHgXgMgNgFf5f7gSgggQgYgBgDgcgUgMgBgcgfgDgSgHgOgYgQgTgWgGgGgfgagIgVgCgWgOf+gUgBgYgIgBgEflgkgRgPgCgJgSgAgUgIgWgfgJgcgN
gVgFgfgLgMf8gXf+gRgKgRgPgJgOgXgFgDgJgGgUgQgTgOgTgZgjgSgOgWgFgUgOgLgSgHgAgUgRgggMgOgNgPgggRgKgPgcgVgVgmgBgagXgOgegZgVgegcgZgagagngMf7gbgGgNgcgBgL
gRgGgVgTgBgUgFgmgJgNgqgRgWgdgjgUgbgbgIgigXgSgTgbgRgagYgYgbgLf+gQgegPf/gLgSgfgVgTgIgSf+gOgVgLgZgYgNgZgigBgVgUgIgdgSgWgagfgUgYgXgRgZgNgNgUgcgXgWgV
gVgVgYgYgUgSgBgLgRgBgWgbgZgfgZgIgPgSf+gVgOgSgZghgXgQgXgdgSgOgNgNgVgXgfgWgegVgVgHgagPfofsgegQgXgYgZgZgZgSgPgPgWf6gBgFgfgVgNgIghgfgVgVgHgXgdgXghgV
gbgRgLgUgagaf7fygggRgigYgqgVgegPgLgVf7gYgIgIghgggQf7gKgcgFgbgCgcgdgYgRgHgagEgRgLgbgHgEf/gNf+gAgVgJgGf/gPgKgVgEgVgZgFgbgVgRgWgWgdgFgMgYgWgYgZgAgS
gWgJgTgRgQgRgNgdgZfhgfgPgUgTglf8gcgef5gkgWgaghgTgTgRgNgXgagcgIghgcgZgKgXgTgRgYf7gQgHf0gggQgGgSgZgagIgjgHgdgff8gWgrgkglgbgfgXgagIgfgHf5gSgegjgPgQ
gQgRgXf5gdgbfvgTgfgXgfgJgIgZgegLgXgZgAgagdgggdgfgXgPgSgZgff7f+gXgagcgHgOgQgSgDgOgPgUf4gYgXgKgfgZgQgQgigQgWgRgIgFgYgegggYgHgLgMgUgcgNgMgUgLgjgUgS
gRgTgIgCgUgYgKgMgQf5gegGgSgRgegQgNgWgSgVgLgOgSgdgEgSgNgngRgLgOgLgWgYgjgYgogYgVgEgXgaf6gCgVfmgggagUf0gRgbgHgRgegCgGgPgWgYgdgLgYgSgUgagHgPgNgYgogc
gigUgRgLgSgdf2f4gYfagRgTgWgOgjgYf/gGgUgYf8gBgYgbgMgPgTgagEgQf6gVgWgQgvgbgbgigVgNgbgWfygEgJfkgUgigXgMgXgSgWgYgPgMgCgNgZglgXgHgIgOgIgAgMgSgZgYgmgn
gTgBgTf5gYgNfdgcgLgOgVgagUgKgjgRgTgxfsgVglgUgjgcgXgRgWgQgLf+gEgSgEgdgLgagHgYgHf2gcgTfmgXgRf2gegLgPgJgggJgUgnfygUghgUgkgPgXgEgXgOgLf+f8gOgbgngOgZ
gdgJgIfcgZgTfugIgWf/gcgAgWgCgVgQgcgaf/gMgXgIgagVgOgTgJgdgdgBf7gMgKgvgQgMgVgOgBf0gYgVfpgTgUf7gegMgWgPgXgNgPgcgJgdgEgXgigXgegNgNgWgbf0gHf7gIgbgggX
gdgbf9f3gJgagAgKgVfUgegVgVgDgfgagUgVgSgYgOgWgggWgHgEgQgdgkgVgGf+gLgTgVgYgYgVgCf2gAgagKfwgLfDgjgbgVfvgRgagEgCf/gJgAgOgPgRgdfmgLgdgSgPgMgEgIgQgngj
gTgHf0f9gOgkgQf+gYfZgagSgPf5gXgOgGgAgMgEgMgQgXgIgVgEgNgUgHgNf0f2f8gQgjgjgdgTgPgPgOgff9f1gQfagbgVgFgMgkgWgPgOf7gFgIgPgXgTf/gdf8gff3gLgAgJgJf+gmgs
gHgTf7gBgEgJf3gOgEgTgYgHgCgSgbf8gIgNf9gIgogTgNgfgBgCf7gGgCgKf5gMgOgVf8gegYgPgTgGgNgLfkgIgNf9gXgJgFgbgigMgLgVfigMgVgVgigigPgZgOgfgTgCfpgFgHghgSgb
gIgRf5f5gBgPgBgJgLgBgkghgRf8glgRgMgVfhgUgagCghgegOgHgJgTgOgIf2f/fsghgPgcgYgagIgDgjgdf4gKgVf7ghf1gTfzgYgOghgngJgGgcgZgVgWg5gCgXgggrf+f3f9f1gqgkgg
gSgVgbf+gZgfgLgFgAflgcgYgMgKgZgggLgcgTgZgUgJgUgegUgJgegVgOgbgOf7gLgXgaghgUgYgFf7f/gXgFfrgOfOgZgFgQfxglgbgNf6f5gNgCgKgbgnf2gJgGgmgTgSf9gKf/gQgqgn
gTgKf9gNgEghgOgHgGfYgXgSgXfrgZgYf/gLfugMgJgHgcgnf5gSgEgNgNgEf8gRgOgKgmgogQgVf7f6gJgJfwfvgKfmgdgKgNfvgngGgPgEfpfvgPf/gigOfvgFf1gIf/gBgAgPfzgPgMgo
f2f9f0f/gEgAgef+f8gCgJgOfyfzgBf0f5gKfuf2f1f4gFfwf2f/f/f4gEgCf9f8gBgNgEgQgOfwgFf8gFf6fsgFfvf6gOgGgOf9ggfzf/gDfaf3glgGgNgKgKgRfxgEf3gFf3gJfxgXfrgV
gAgFgFgFgQgRfPgKf8gBgggAgNf3gkgOgFgAfxf6gQfogDgcf+gXgBf7gOf0f2gHgBgZgKgegBgHgPgCgVgKgFgRf3fogRgAgKgTgGf/gLgNgEgKgIf9f9gagEgFgHgVf7gTf7gPf0gLgXge
gEgbgKf8fwgKgGf6gTfrgYgFgZgQgBgOgCgUgBgOgJgFgVgWgNgTgMgPgNgVgBgRgBgOgIgcgSgOfrgLgGgIgOgCgEflgUgTgJgQgdgNf8gEfzgEgYf9gZgNgVf3gGgWgZgKgDgMgGgLgTga
gHf/f5gLgEf7fsfnf2fogVgNf9f5gXgCfvgBfxf6gXfygNgXfzfvgGgIfngFf+f0f3gCgkgWgHgHf8gGfsgBgUf6f7f9gcgKfzgGf8f5gBf2f5fugHf/f3gQgFfufpgUfygIf8gAgTfsgagM
f6f5gGf7f2f9gDgCgDf9gJf6gCf+gFf0gGf3gFf2gCgEgEf+f3gEgMgAgOgJf9gGgIgJfygOf2gIgNf/gGf8gCgJf9gEgAfygMf8f6gAgLf4f6f7gCfzf8gFf1gDgEf/f/f8f6gEgJgHgLf7
f7gHf9f0gMgKgGgHfzgDgGgOgFf6f/f5gMf+gBfzgNgKfygBf5fygJf/gLf3gGgNgEgIgMf8f4f2f1f3gKgBf4f4f1gBf1gJgNf2gHgIgLgGgHgOf/gDgAgDgLgAf4gMgLgCgOgLfyf9gMgB
gMgGgDgIf8gOf7gLfygDgGf7f1gHgNf3f0gLgEf+gDf2gIgGf4f6gEgAf2gOf4f0f8gLgKgFf8f9f/fyf4gNgBgDgIgOgHgNgKfygBgGgNf5gFgCf+gOgOf+f8gBf6gGgOf6gJgGgCgLf3f4
gBgDf4gIgNgJgDf7f2f9f6f6gFgJf6f5gAf0gCgOgCgLgNgBgOgGgLf4gOf6gHfygLfygMf7f2fzf2gKfzgJfyf7gDfzfzf7f7gDf3gKgMfzgAf5f7gJf4f9gHf/gMgDgGgOgOgMf7gMf6gI
fpfrf7fzgef8gcgGf0gUgsgMfif2fsf1f2gJf5f8gBgFfqf0gWfZfngff9gaf7gVgTgQf8g+fxfyfpf4gQfugSgKgDg2gugAf+f6fkfzf5gSgafqfxgAfrf1gMf3fqgSgPgYftgXgOgugGgi
f3f0f+gHgTgGfxgBf2gqgVgYf6f9fpf+f9gXgigIf/f3fVfpgffmgCgWgJgGftgcgUgXgBgrgCfrgOgUgIf0gCgAgDgDgngMfpfwf4fogAf8gQgGf8f3gDf4gCgGf4gFghgWf+gXf8gmf0gO
gCgBgPgkfrflfHf7gAgYgRgSf9gdfVf0fygIgZf7f9gIf2f0f5f5fyfrgYgPgLgGf5gafqgrgJf+gXgDgbfygMflfof8gbf9fxf2fpfwfugTgJgHf1fyfXftf4gAgFf/gQgGgOgPgAgTf0gu
fyf7gIgMgWf8gJfmf7fzgdf6frgBfrf/fXgVgMf3fvf3fpfbf5gTfkf+gJgSgFgSgHgagEgqf/fwgUgRgHf6gIf3f8gNgsgJfufxfof3f3gGgWfkf6fufqfngDgAgEgJgTf+fsfwf1gngNg5
f/frfjfwf+gEgygLgQgRgngSfvgAgGf5gPgKgNgKgFgFf0f8gTf7gWg4gTgOgbgngSgWfVgqgEf9glf7gLgEgbgMgJgygwgVgHgCf3fxgMgbgUgUgXgXfjftgmfVf5gRgDgMgXgCgKgFfSgb
fuf9f4gGgRf9gVgQgFgigVgMf+fwf/gEf0gugEgKgGgNgBfwgbfzf9gyf6gAgYgHgTgOfYf0gHfrgSf7fxf2f7gKgCf9gxgUftgAgNf5fogJfUgHgWf2fnf+gXf+fwf2gSgRf8gGgFgVf/gp
f2fsf4gJgVfzf2gXgWgsgsgYgAf5gEf8fzgIf/ftgIgHf5fof+gPfwf2gHgQgLgLgLgSfOgmgCf4gQf4f8f9f5gBf8ghgUgNf5fuf8gDfxgXgJgKfafxf+fjfwgXgKgjgDfhgQgGgFf4gNga
gOgFf5gOgVgCf6f9gAe9gqgaf9f7e2f/gFgigXfyfcfvf/gDgpgXf1gXgVf3gAfvfvgQgZgvgOgTgTf0gLf8f8f5f8gJglgigGf8fogJgFgRgOgRf/fvfwfsgDgcgJgVgbf6f7fzgxgpgLg8
f/f5f6gIgRgMgQgTgPgTgmgQf6gHgEgFgPgMgagNgPgSf9fpgIgJgNgSgSgHgcgHgCgLf1gggGf6gJgEgCgLgggHgDf0gugYf6gIf5gCgGgOgFgMgPgGf7gKgYgGgEgNf1gZgMgSf7gHfsgI
f4gBgVgDgNf8gbgOgLgJgigJgAgBgDf/f/gCf/gFgFgMf2f7gTfrf9gkgLgTgIgGgWgPflgOgBgKf+f8f+f4gHgDf9fkgsgBgVgEf2fzgGgGgAgBf8fxgNf9gTgRgIgMgFgWf+gEgOgAf5gL
f6f0gOgSf3gDflgDgCgngRgKgCf7fyf6f7gFgOf+gVgJf8fvgDgHgKf2f0gMf9gKgRgbgEgQf7gJgDgHgCgDf9gJgNgDgsgBgIf4gBgBf2gMgQgCfnftf7gFgSgOgPgFgJgKf4gGgJgUgVge
gOgMgLgHgfgAfxgDgKgKgDgFf4gMf0gKgHgXgUf2f9gHgAgAgdgUf0gef5f8f8gPgZfrgDgvgCgLgcf6gPgLf5gFgFgJg5gSgKgLfZgQf9gEgQgFfuf2gDf+gFgUgSgQgbf0fzgCgKgagKg6
gDgBf2gLgQgEgagKgJgGgfgLf8gOf4gKgFgWgSgAgFgbf5fygMgFgJgKgOgHgSf/f6gMgFgWgLgJgBgJgIgIgigJgGf5gYgKgFf5f6gAgFgWgJgRf1gIgEfwgafzf7gVgSgdgJgAgIgYftgS
gIf9gMf7f+gFgHgFgDgJgSgRgEgBf3gHf2gQgJgAgLgQgCf5gEgAgBgRftgWgBgNgHgHf1gFf8gHgGgAgAgFgHgDf8fqgbgJgTgEgDf7f6gFgDgDgAgFf+gBgEgLgCgFgHgSf6f8gDgIgHgQ
gGf6gFgCgPf+f5gEf+gWgSgUgGgBfwf8f4f+gCf8gdf3f8fygNgAf8gAgPgOgAgSgAgDgPgQgFf/gMgCgVgDf2gDgDfrgXgBgCgMgHgFgIgFgUf+fyf0gIf8gPgLgBgKfzgFgCf6gRfxgLgT
gJgFgTgEgHgNf4gSgEgVgJgNf9gRf4gHfxgXf9f/gKf5fxgOf2gIgBgXgXgBf+gLgDf7gJgZgNgDgEgBgDf6f6gQgDgTghgFgMgHfogCgIgIgRgNfvf6gFgCgHgYgKgNgdgIgDgQgOgMgGgg
gCgBgHgEgFgCgdgPgDf6gJgRf/f8f0gGf7gNgMgDgKgTf4fwgAgEgAgEgIgAgXgGgFgRf1gcf/f+gAgPgIgEgfgBgMf1gSgSf1gIf6f+f9gZf5gFgSgKf/fsgCgGf3gUgNgHgGgQgFf0f6gY
gKfugJgEgEgFgGgEf/gCgOf/gGf4fegEfuf+gAgGgPgMgMgGgVgKgIgEgPgFgGgKgTgOf3gVgAgDgTf/f/gIf1f8gGfigMgIf8gTf+f5f4f7gOgKgDfuf4fKgMf+f+gKf4f+gCf7gFgCf+gU
gBf/f+gNgXgAf1gIf4gXgNgNgNgCfggEfqgMf0gKgKgJf8gKgIgCgHgLf7f5gBgPf2gBgBgQgFf7f9gMf8gCfagIgBfWgEgMf8gQf5f/gPgGgUf/f8f5f8fpgSgDgHgFgOf5f7f6gRgKgIgT
gBgDgJgNgPgBfogVf+gUgcgMgGgTf6gGf8gRf8f+gBgBgAgHgJgagHgLgJgEfwgJgAgWgMgPf/gUgMgKgHgFfsgQgPgLgNgJgFgSf2gCgLgIgTgBftgCgBgJf9f1gAgNgJgIf/gSgTgEgAge
gBf2f9gMgNf0gfgEgCgAgHgOf1f8fpgLf3gSgagGgEgIf3fnf9gHgBgBgAf6gbgBgCgNfxgSgAf5gIgMf9fqgjf+gEfpgQgEf1gUfrf/f8fQgIgIgGgKfwfmf+gAf7gLgIgDgRgMgHgKf7gV
gJf1gCgAfsf9gEf7gDfzgVgOf9gOfFf+f9gAgEgJgBf/gCgAgEgBgDgMgMgagNgPgRfyfkgOf2gHf5gHgUgHgOf/f5fjgUf9gJgGfvf8fygTgDgIgQgFfhfMf/f9f/gHf4gJgBgEgMf8f0gc
gIgIgPf9gQfufvgMf+giglgKfzgAfRf7f5gEf6gEftf1frgEgJf+gCgFfkgIf1gGgOf8gMgXgAgJgYgOgigDfhgGf7fpgHf+gGgEfzf5f5gVgKgFgRfxfwf0f/gDgVgCgAf+f9f5gKgbgBgF
gMf4gDf8gNf3fkgIgBghgggDf8gQf5gGgCgMf+f5f3fwf1gTgSgCf2gDgRf6f8gMf+gdgBgLgHgHgLf8gJf4fpgNf9gYgKgOf/gNf2f/gAgKgBgKfsfzfvgOgAgIgLgQf/gDgMgNgLgTf3gV
gOgGf4f5gHgHf7f/f7f6gAgFgBf0gKgNgDgNgKgNf+gJgFgNf/gDfzgBgGfzf6f1gOgJgIf5gEf8gIf/gJf1gGgGfygKgEgEgLgNgBgEf+gMfyf7f/gCgHgCgOf8f4f7fzgOf3gMf1f1f2fy
f1fygBgAgOgHgGfzgEgKgEf1gDgFgEf2fyf1f1f7f5gGf0gNf7f1gKf1f7f4gDgLgCgAf7gIgGgDgBgIfzfyf3gGgFf9gGf/gKfzgGf1f8f0gOf7gOf+gFf4gAgKgEf1gOgJgNf6gJf4gGf5
f6gEf6f5f8gGgGfyfzf1f0f8gFf5f7gAgHgOgIgKgMf+gAf2gCgLgLgBgFgBgCgDgAgDgAgMgOf7gEgIf+gLf4gHgCgIfyf5gOf9gOgBf7gLgFf0gGf3f+fyf6f/f2f4f8f7f5f9gHfygBgG
gFf7f8f2f9gOgFf3f/gFgEgHgNgFf3gCgGfygEf/gKfygMf4fyf5gEgMfzgNgDfygJf7fzf9gFgFgDf9gMgIgDgGf9gBfzf+gCgFf2f+gOgFf0f/f9f7gOgIfygJgDf2f/f8gMf4fygIgKf+
gGgKgegDgHf2gVf8f2gif4gafdgtfsf3gYgEf8fufufxgNgPgRfrfmgSgPgHgJgBgGgEfxf4fuf4f7gUgNfogagSf2fcgBgTftgOf1f4gEf9gSgMfwgGfggHgJgEgEgLgKgPfkgHgXf2fmgZ
f5gAgBgfgYgDf6f4f2f8gSgNgJgNf9f9gNgZf8gDfxf+fofqgdgBf/fwgCf7f1gUgBgDftgcf2gGgWgGgMfsgQfwf9gGgDgBf9f9gDf+f9gTf5f+fqf5fhftgMgdf+gUgWgLfogZf/gLgMgB
gHgDgJgRgTgBgDgWf1f9gMgTf9gQgFf9f2gHf8flf1f7fzgGgLggf6gBgNgUgGgPgKgjf6gOfofygLgDgXf8gTfsf+gUf8gFgKgGfjfzfzgZgDfpfvfzfyf2gRgKftgQgFgHfygUgDgLf+gc
f0f7gVgMgMgFf6gWf0gQf8gVfzgbfrgBgGgAflgKfzfff4frgYgRf9gKgRgfgDgWfugef2gGgFf7f/gcgNftgSfggAfUgKgTf6ggfygFgFgBf2f1flf9fgf5gRgIf1f+gGf9gEgSgJgFf5gu
fzf+f9f5gigCf2gDf9f7gPgLf8gOfvgAfwgLf1gDf+fvgFf+gfgGftgLgKgIfxgNgbgOf4fkgBfsgrgHgVfigYf6gCgcgCgVgSgHfmftgLgNfvfafkflf0gAgyf8fugIf1gdf5gOf9gqgPgZ
f5fogCgQf0f4gVf6fYgLgCgPf+gIf/f1gCgafsgFf+fkgHf/gOgHfygKgQgWfpgFgPgSf0f5fqfugKgRgWf9gHgZfjgUfxgTfXf+gKfyf+gWfyf7f6f5gBf+gagKfigegAf2gCghgPgPfof8
f1fxgVgCgAfsf7gLgDgJfvgQfmgXf1fXgGgYfkf6f7flf8fsgUgXfngjgJfwf2gUgSfugFgWgGfsghgagMf4f2f8fzf/f7gFgVggf+f2fwf+f3f6gAfRgQgJgkf/fngZgDgcfygPgWgIgRgD
fegAgZf5gOfbgWgFfsgEgNgPgDgMgGgCgLgUgAfsgOf2f5f6gQgMf1gPgUgPfwgcgSgDfwgUgMfsgHgUgHf/gGfsfogOgIf9gDgVfmf8gNgIgFf8gFfzgEf/gYgjf0gKgHgNfwgPgEgSfwgT
f+f1gVgQgWf3f9gGgEflgMgMgWgNfpf4fvgUf/fZf2fxf9gAgkgSf4gHgKgYf6f0gcgIgGf1f5fTgNgVgIgAgLf8f2fif9gcf1gMgFfhgCgLgBgOgTfwgIfzgHgSfpgUgCgWfjgPgQgIf1fm
frgIgLgMgLfvf4f6f/gLgOgKf8gNgGfrfSgEf3ffgGf2gCf1gNgWf6gKgPf7fggagSf+f+f9fxf6gPgcf8fsgGgVgHgQgDgLgKgFf/fufngPf/fVgCfqgOflgegHfvgDgIgVfqgdgQgNf0fs
fafjgagVgWfrffgMgBf/f+gOgRgUf9f3f3gLfqf5f5fmgKgZgZgZf2gNgCgTfUgRgXf8gPf3fdfigVgIgCgDf5fsfugcgVgcfzf9f/figDgEf5gCflgMf7f9gTgUfygQf4gLfngXgWgIgHgH
f4fygSgRgPfzf1gRfyf9gBgTf4gTgIfogIgZgSfcgBf2f+gJgOgKfrgQgIgTffgWgSgOgFf0f4f9gSgbf/f4gOgSgFf2fygxgKgSfqfkgGghgBf9gNf0f4f2gEgIgDgPgbgVftgFgqf/fmgW
f5fzgDgMgSf2f9gBf+f9gsf/fvgQfpftfsf9f2fkgBgEgLgIgagMf6gPgRgQf8gVgSgKf2fff5fvgOgBgSgHf2gHfsf1gJgDf9gHf0fufngGfzfzgFfnflf2gYgWfygMgQgNftgegEgRfmfr
fzf3gcgUf1f0fyfvf5gAgFgVf6gQfkfxfugXf1f1fhfsgCgAgJf3fsgcgCf/fjgHgHf2fzf3gDfsgTgIgagFf6f7gAfpgYgTf+gUgMfqfxgPfufufogAfnf0gMgVgAgVgBgZf0gXgCgLfvft
fqf5gLgLgGfzfnf7fygIgKgagEgVfwfwfegPf8f7fuf7f/f5gLgbfqgHgXgKfrgUgGgJfzf8flfbgOf8gcftftf8fpgNgHgRf/gQgCfuf1gUf3f6gOf6fpf+gLgQf0gHgSf9f7gZgXf/f2f7
gGftgTgNgFf9fzflf0fngUgRf3gLf7gDf6gKfzf7fnfzfkgFgCgMfqgDgRgKfkgggRf6f2fvf1f5gPgSgPfuf5f1fjgLgjgDfxgNf9f3ftgSgRfpgOf9frfpf9gFf6gPgUgSfzgOgPgWgAfv
fvfvgIgOf8f6gFfngBgEgSgMgBgYf6fzfwgCf1fvf4gPf6f+gLgJf7gqgOgFf5f6gQgQgEfwgBfzgegCgRgDgHgEf8f0gIgigAgLf7gIf8gQf+fyf6f5gNf0gIgffsgdgJgWf7gUgZgdfwfz
gFf3gIgNgGfzfvf3gBgHgPgLgCgGf7f0fkgTf6f2gGfzf7frgEgPf2gNgLgQgBgXgRgFfxfqfwf0gLgMgGfzf6f9fzgMgNgYf1gVf2f+f0gTf9f1f9f7fpf2f8gEfvgSgPgJf1gYgWgHgCf5
f4f4gIgOgNf3gEgBgKgLgfgOf9gQgDfqfugJf5gBf8f7fhf+gegMf6gQgMgafvgJgbgaf5gCf3fvgRgVgSfwf4gDfzf+gLgMf4gRf1frf3gOfygDgCfxfmf7gSgRgDgRgPglf/gQgIgEfugA
f9f4gjgbgNf2f7f+gDgPgTgOgEgJf1gIfygUf4f2f2f7f0gEgggUf6gAgWgSf3gWgTgSf5gKgGfsgLf9gOf3fsf3f7f3gFf/ftgCgdfnf5gRfngBfpfrf3fkgGgWfrgPgUgKf6gOgHf4f9gM
f8f0gJf+gQf3gPf1fyf5gSgEfzgFf0ftgBgbf5frgAf6fyf6gbf9f4gLgWgHf6gQgJgjfcfsfrfxgQgcgEflgPfzf4gMgGgbf3gagFfuflf7f7f1f0fzgBgHgZgCfxgagHgSf6gGgTgEgSgV
f5f1gJgIgTgBf/f9fugCgRgXf2gKfofsf8f/f8f6gKfyf9ftgOgRf5gPgUgZf7gGgLgRgEgEf2fxgggEgKfxgOfzgCf8gAgff+gAgLf3fhgLgDf0gGf6f7fqgBgEf9gcgHgHf5gZgKf7f6gP
gFfegFgQggf3fwf8fmgCgUgNfwgTfyfzf8gKf7fqftf0f3f+gOgXgHgDgdgGgDgNgMgNgCgDgEfvgOgLgIflf8fxfzf6gNgQgDgGfzf7f6gBf/fxfufzf6f1gPf5f5gQgMgOfrgQgNgMgIgQ
gHf7gWgQgagAgFfrfuf5gFf2gIgHgRf7f5gGf/f5gKfvfwfrgpgbfigIgQgEfkgTgbgxgMgTgGf5f8gXf9fjgHf7f0gHgWgRf7gJgBf5ftgIfogAfwfuf+fwgYgPgBgVgQgRf3gQgJgFf/f9
fcfKgIgKgFfkgWflfpgdgCgEf9gRgNgHfmf6gLflfvflf/f6gGgjfagPgXgDgMgHgCgcf+f3f9ftgCgNf1fwgXfsfegigHgTf1gFgEf2fxgYf0f5f+fngHfugMgEf6gcf9gIf/gLgRf9fwgY
f/ftgIgCgCfggBf2fzfzgOgOffgSgBfsfugMf6fugDfrgHgGgQgXgDgRgCgWf7gOgbgff/gGf6fzgJgRgFfrgDf5f7f1gIgPgJgBf/gAf5gOgCf7f1f9f4frgXgMf4gUgZgMf2gKgYgQf5gC
gDfugZgQf+fzgFf0f9gdgKgLgDgTfgf0gJgFf6f2f0f4fuf8gLgPf2gTgZgWfzgHgTgDf+f7f6fzf+gagjf+gKfzfxfqf9gdgUgLgHf6f1gSgIf4gBfqf2f/f5gPf3gEgVgHf1gPgTgIgCf2
f2f9gHghgaf4gGgLf2frgBgFfvgVgSgKf5gVfzf1f1f1f3f8gXgWf7gCfygGfpgMgCgVf+gYfjf+gRgIgVf/f9f3gQgKfogWfrf5gFf7f+frf/fqfsf8fjf3gYgSfRgQgNgOfof3f5f/gGf+
gBfygHgGgdf2gFflgFgYgDf5flf6f0fdfpgHgCfbf5fugBgGghgQfxgPgEgEf3gKgTgKf1fgfvfwgLgMgOfsgZflfvgHgFf+gEgLf2f7f0gJf3f8fzf+f5fogVgEfugFf4gPf3gFgRgKgIf3
f8f1gRf6gdf3gEf9f5ghf7gOgIgKf7f9f/gRgAf9fofzf6fsfugbfZgJgPgNf2gQgHgWfrf6f+fpgjgLgXgVgEfkgQgLgLgXftgLgKfxf+gCgMfwf3f0f0fwgKgSfogZgKgQfqgMgRgPgSgI
f9figPgIgXf3gRf5ftf6gKgJgLgFgJf0fngLf8f2f1fpgDfrgWgOfjgQgagLgEgbgPgNfggIfxflgCgNgJgDf7flgEflf7gKgGgMgDgHgTggfkfxfZfzf1f+gEgNfvgJgngHfigGgRgegLfg
f5f5gEgUf9fygIf1fvgFfxgNf+gRf0fwgBf3f1fbfPfzfyfzf+gRf6gMftgNfugEgKf/f/f8f+fngJgRgifxfif9fdfAgSgqgEgYgCf/f2gPftfwf9fpfqf8gIgXf+f9f3gBfmgCgXgAgDfv
gCfngXgFgCftgdgBf2fmgQf8f6ggfxf9gBgRfvf+gMf7gFgIgNgJf/gMgHgTf0gSgXgYf4f8f+fzgOf3gJgOfmgHgAgEgagQfwggfpf+fZgef1f5f9fzf7f5gFgUfuf9gNgTfkgVgKgKgVf2
gKgAf8gKgRf5gXf0fnf5gygWfrgHfdfzgSf6fzfxf6gFfsfsgKgDfbgAgSgffnf4gAgZfpgPf+gEf/gLgRftgKf2fsgYgFgTf2gDfsfpgKgMfqfsf+fafugBgCgMfzgSgPgTf0gEgNgQf+gL
fwfYgRgGgRf8gPgWgOfegXgJgAgRfWfvf/gFf3gBfvf1gAf3f5gUf1gSf/f4f0gCgMgFf2gTfwf6gPgHgWgGgIftfsflgef6fqgQfxf4fmfwf8fwfqfmfgfrgEgKf4fpgVgEgBgTgHgegJgE
f3fzgNgagXf9gFfuf/gJgNgZfxgVfpf7gCgJfofof/f6f2frgNgXf8gdgagbf3gLgYgcf8f3f8fkgIgOgKgAgHfsf5gRgRgZf5gDf2f9gHgMgIfpfefffxgOgQgQf4gLf8gcf9gYgngJf1gR
f5gIf/gafwfhf7gKf7f4f6gSflgVf8f4ftgYf/fdf0gAgCf7gRf6feglgPgZfpgrgBgagIfvf1fogVgWgNf/gHfwf0f9gIgMf/gnfkfygTgRgFf5gDfqf8gFgMgAfngLgPghfggagcgCfzf2
fqgEgQgMgWgQfigJfvf6gIgVfrgVfwfwgHgDf6fvfqfxfyf7gVgWfpgOgcgmfzgTgXgagCfnf/fhgUgWgQf5f/f/fzgJgqgPf4gGf6f6fzgJfqfwgIf4gAf3gVgWf8gGgMgPfngJgagEgAgA
f3fwgTgMgkgEf4gAf2f/gSf2fugVfqfof3gLf/f1f1ftfjgBf6gMf0gHgHgRfvgUgAgMfzgFgDfvgUgPgbgIgZfvftgQgWgXfygegFf8flgIf3f2fwfsfzf0gQgdfjgKgegVgAgdgHgCf6f3
fyfygMgZgSgQgJgAfpf0gRgffpgMf7gGf6gTf7f4gDf/f2f6gSgQf1gIf8gFf5gOgKgegBgKf2f5gRgLgxf/gHfwgGgAgVgGf0gKgBfxf5f+f/f4f2fffif5gFgMf1f4gSgLf5gIgOgIfgf2
f9f4gNgGgCfofwgOf2f7gGgdfqgafjgBf2gUf2f2f3gDgKfngigGfrgVgYgKf0gWgjf/frfpfUf0f2gNgEfmgPgMfnf0f8gVgCgOf+f8gNfzf8f+f1fjf5gAgKgYf2gdgRgTfjgWgOgSgEfw
fsf1gPgZgVf8f/fwfzgIf7gafsgGgCgBf8gOf+f7gRfegDgGf+gUfvgJgbgRfrgUgTgVf/fmf5f5gMgEgJfuf4f8f7f6gSgOgAgEgDfzf3gTf6fnf0ftfugBgHgQgDgKgGgQflgZgggEf1fu
gBf6gNgRgLf7gHfqfzf4gVgVf3gTfkf2f/gRgHfrgFftgHgEgVgUfigFgPgFfxgbgdgBgAf7f4f0gOgXgOfzgHgBf+gcgdgaf0gUgCfngKgVfrf1f6f8f+f6gegWf/gZgBgOgFgFgSgXf7f2
f1gHgRgKgPgJgVfLf1gZgHgRf4gfgVfkfxgRgMfwgIfpf5f2gPghfygMgfgHfogSgYgKgJfsf2fugYgLgZf1f4f0f7f3gEgIf6gOgNflgAf6f1f3fyf3ftf9gPgWf1gRgPgRf/gPgRgZgFgG
fnfqgjgMgSfigBf6gJf1gfgSgPgMgCfkf/fwgLfqf4gCf3f9grgRftgLgNgVf9gXgagBgRf1f8fogUgUgHfygLgHf8f9gJgUf1gOfzf+fvgYf6ftgIfigNfvgdghfYgSgPgEfwgJf/gVfwf2
figEgQgdf4f7fwfofzgFgAgWfpgGfuf0fxgMgCf3f7f+fmf/gCgQfxgKgXgafygJgVf3fzfjf1fjgQgJgagAf8fnfqf7gLgKfogWftfzgGgPftgFflfuf5gCgPgRf/gHgRgMfwgQgOgVfpfh
fyfugTgRf4f6frfwf/gGgMgef5gQgIgRffgTf/f5f0fwfqfrgqgNflgggBgLfsgLgFgHgBfmf4fmgIgqgGfxf1gHfyfkgBgSf4gJfzfrf9gKfzftfxfzf5f6gTgTf7gGgbgUf5gCgZgRf9fn
fjfrgIgegIf/f4f+fugGgBgKf3gYgPflf8gOf4f5fyf2fhgCgVf6gAgJgbgPfugTgLgQgFf5gDfugVgWgVfuf6fgfwf9gQgcgBgZfyf3f/gffwf6f0fzgKf4gLgUfqgfgIgKf2gEgTgSgGfu
f8fugWgYf9fwgFfof6gHghgWgFgPf4gKf9gNgNf3fvfwgDf/gPgPf0gKgRgYgAgRgVgUgJfsgBf7gdgQghf7gGgNgJgDgegJgEgMf0f6f8fyfyf7frf8f2fugYgMfvgKgFgEfwgMgagXf9fs
gBfngbgKgSf4f3f0fhgGgfgSfugNf3f0f+gMfyfkf5f1f4fzgRgHf2gUgSgQf0gbgQgPfffyfrf2gNgZgCfxf7fef0f3gEgUgAgJgCfkfsgNfzgDf7f4fjfpgJgegAgLgUgDfegMgWgKf7fv
f1f1gDgYgLf+fxf5fsgGgPgNfngSfsfpfygXfsfffxf/f7gJgFgYf2gMgXgffvgLgCgTfyfxfefugVgRgPflflfvfwf6gEf+f2gMf6f5gCf+f7gFf5f9fngFgCgLf2gLgOgPf3gSgWgkfxfx
fufogYgIgVf0gBf5ftfxgMgPf5gJfzf8gUgEf2f1f+fjf4f1gFgSfygOgVgYf7gfgZgJf0fvfvgBgLgugMgBfaf0f0gEgSgMgNgPgIf0f8gggJf1gFf6f3fzgkgdgDgBgMgPf/gigcgZgKf5
f2f8gZgMgNf8gCf+f4f4gHgJflgJfqf4f5gPf3f1fxfxf4fkgFgBfngfgLgofzgRgVgMfufof5fzgOgbgUf3gJfvgBfxgPgZfzgGfnf3fygSfxfxf+f1gOgBgZgNf7gcgcgYf4gYgbgZgCf2
f3f8gdgWgSf4f+fzfvgJgVgDfvgTfzfuf6f6gFfyf7fzfof0glgPfxgXgBgMfzgLgOgNgCfqgAgBgWgTgHf0gBfyf2gKgQgOf3gRfyf8fygOf6fngMfyfmftgGgUf0gRgVgOfsgfgLgLgAfw
f1f8gTgUgOfqgDfuf0gJgNgLflgPf8f9fngJgAgBfoftfsf+gSgJfxgPgegLfogNgMgKfxflf7fugNgTgVf/f9f0fsf3gUgNf2gSf1fyf1gHfgf1fyfwf5f4gWgbf3gbf4gRfxgMgQgIf1fq
fxf+gdgVgJf2fhf3fnf4gHgQgHgSgBfkf7gVgCf0gHf8f4fvgZgKf3gLgdgOf3gUgWgVgRgCfwfzgTgOgYfkgMf7fzgIgUgVgHgZfuf3fyf/gUf3f+fpfsf7gQgJf2gDgagUf3gagJgOgOf1
fwgDgXgcf0f2gBfof2gYgIgGfvgUgCgBf3f1gUf+fzf7fxfvgRgefwgWgMgOfqgggTfzgVfffrf4gKgIgVfzgUgCfhf/gCgKfrgXf9fefigKfzfsf7f5gEf2gCgDfqgEf8gUf6gSgYf3f+fr
fzf8gNgXfxfhgcfkfvgDgYgJgAgTfigKfxghfsgDf2f6gCf0gPgSfrgOgMgdfogbgRgNgWfvfmf8gSgXgIf9gHftf7f+gIgQfsgHf6f2fxgAgDf4gPf3f5f+gdgSfygQgHgSfvgXgIf9f4f5
f0f0gagSgVfxf5fzfuf0gHgYgBgNfyf+f/gTf7fmfyfwf8f1gZgQf0gNf/gVfdgVgOgHf5f0f7fmgLgSgafngDfxf9gQgcgZf/gTgHfsf6gOf8f8gCgEf5f7gSgZfxf+gIgsf6gOgQgPf+fh
f1fZgMgZgdfnf6fqf3gBgHgjf3gZf3fugJgPgAfjf8f2fzfwgLgMf2gKfzgTfygSgJgOgIfjf/fngUgOgSfngOfvfof6gVgUgXgQfvfYfpgWfxf7ftf/f+gIgOgUf0gHgWgcgTgPgqgPgTgT
gCfzgGgcgRgBf+fufvfzfxgGfngOgJgEf6gWf4f9fzgMf7gDgpgLgFgpgjgXgOgogtgUf2fcf5f7gQgWgbf6fyfifffpgegAf8gef2ftgOgBf6fxf7f1gDf4gBgHf9gUf7gZfYgegBgEgLf8
fgfzgRgHgEfygNfxfvf8gCf7fwgSgCf3fqgFf3f2f8f2f1f1gMgLf2gNgAgQf6gWgMgJf6fzf7f6gfgLgZfpf+gDfyfugXgZf1gdfrf9gLgEf7fxf7f7gNf2gVgSfugDgSgHfpgcgfgZgOf+
fkf+gHgOgGfxfrf5fzf+gYgSf+gRf1ftfjf6f5f5gKftf/frgtgFf2gfgBgLfrgIgmgCfkflfwgCgCgUgWfzgBf6ftgVgWgVgCgAfyfsf6gIf3frfqfefvfvf/gQfzgZf+gIfsgcgMgLf9fk
fqf0gLgWgMf4f9fqf5frgNgNfggPf6f9figYgGf6f7gGgPf+gbgJf9gigRgXf2gZgRgRflfkf5gGgkgOgNfqfyfvf9gLgbf0f0gUf5f1gDgOf3gFf5f2gJf7gCgYf9gSgCgPfsgcgQgTf4fT
ftfugTgNgFfngQfqfnfpgogOf8gZfvf4f3gefxf0f1fifxf6gSgZfVgJgTgffXgZgSgMfrggfzf1gagagZfyf/f9fmf9gkgefzgWfuf+f3gdf/f+gIf4fpfsgZgOfsgagmgWfagWgYgdfzgP
f5fwgOgTgTffgPfkfeftgagWfrgYftfrf3gVgLf6fzfnfwftgagNf0gWgfgKfigbgcgZfygLgAf8gUgVgQf2gGfwfxfcgYgSfzgSfkf9fjgafmfofkfWf1fzgKgKf3gSgRgffpgUgcgSfogK
fefrgZgWgUf5gIf2f2f5gcgNfzgZftfzgBgRf9f8f1fmfyfrgHgnfcgsgWgUfhgTgcghfugEfpf9gRgkgLfsflfsfxgBgPgTf0gUfufffugSfufkf0fhftfhgcgJf9gPgMggfdgSgLglf4gN
gEfzgagPgRftgIfPfzfkgrgZfsgFfyf/fsgTftfwfnfrf0f8gPgRfjgdgSgMf0gLgdgsf7gTf6gMgigWgafogAf+foflgigMgDgKfzfyfxgYfifdfqfefrf3gWgZfvghgYgPfngOgggrgHgY
fof9gbgQgSf1glf5gBf9gfgfftgDfqftfzgOfnf7f1fwf0f5gqgZfrgVgbgVfqgagUgMfhgRfigBgMgOgTflgIf4fjf0gLgUf5gRfif7fpgYfofgfgfufvf4gggTf3gQgXgUf2gJgagRf5gK
fsf6gRgagSfegTfpf1fxgigRfogXfnf7f7gVgBfvfxfnfof2gjgcf1gQgVgLfvgagNgTf7gSfuf0gUgRgUfvgHf6fegEgagUf3gQfkf1f8gVf3f9fwf1ftf+gngSf7gSgZgkfwgTgVgPfwf+
f4fzgdgZgNf7gFfkf4gLgggLfygUfkfqfggYf9gBfjfxfqfygbgSfigNggggfngZgSgLfxgUf0gDgTgagIf3f/fkfsgfgMgOftgVfifyf4gTf0fhfjfpfyfrgdgSf4gZgPgTfwgQgXgOf3gb
fifwgYgPgIf+gOf6f4ftgbgIftgSfogHfngRf/fqfnfjf2fpgSgcfmgYgdgBfzgZgbgUf2gaf/f+gggWgafvf8f4gCgUgfgJfxgVfzfmf1gdfsfdf2fmf0f5gfgcfogggXgSfuf+gJgSftgb
fbfrgegTgXf6glgBfzfhgtgYfvgQfjfyfngWfvf9f7fofuftgKgHf7gigegafsgGgbgOfjgZfsfpgXgSgZffgJftfngGgWgTf5gLfufzftgKfpf0gFf4fsfqgUgRgGgSgdgKf4gcgdgkfhgR
fifigYgSgXf1gHfbf0gCgQgWfqggf7f7f1gMgIf5f6fxfjfwgegQfwglgjgcgAgfgMgWfbgRf0ftgWgOgbf4gAf7fwgCgUgRfqf/fufrfqgVfjfxfgfbfqf8gagZfzgfgjgUf3gagYgQf3gM
f1f7gdgOgmfVgWfmfrgSgdgXfwgJf/f8fuglgAf8fpfxf5f1gdgYf1gkgagRfogjgOf/fbgIf8fegQgWgVfngNfuftfqgLgXfqgYftfqfzgdgAfsfvfYfrf7gfgVfqgSgdgZfrgYgjgQf2gk
gNgBgTgLf5ftgNfmf4f2gRgVfkgPfmf1fsgWf4fxfrfyfmfzgagOf0gSgqgKfzgUgYgggAgdf7f+gdgigWfqf/f2f9gUgogPgBgRfpfofrgNf4fwfpfqfyfxglgYf1gZgogPf3gPgYgdfpgn
fyfogMgKgUfoghgMf7fegogPf4gUfvgGf0gigCf6f2f3fxfegZgFfzgYgagXf2gcgYgUfygQfrfqgegCgOgAf+f6f5fsgjghf1gPfvfngGgUf8gAftftfaf4gXgQf7ghgWgSfugTgMgNfcgP
fqf5gQgWgRf3gSfvfrf1gqgXf0gKftfsfzgrf6fxf4fzfmffgZgKf+gWgZgdfwgdgKgZfjgafffsgWgQgPf3gFfxf6f8gmgRfhgYf0fxf1gMf/f9fgffftfxgUgcf+gggLgXfzgYgQgcfjgV
fmfjgZgSguf2f2fxf9gMgrgTfngUfjf/fZgJfYfwf4f5f8flgagWf1gWgNgAfygJgagnflgUf1f0gLgMgdfrfqfwf0gBgygQfpgffwf3fugpfwfuf7fifofygPgQf1gXgdgZfwgogRgYfvgn
f1fygWgVgefrfof3fsgJgegRfqgUfufpf0gggBfyfffufwfqgYglgAgYgWgVfsgSgegFffgjflgDgZgegdf5f5f7f8gogsgdfrgifhfuf9gXfwf2fzfzfkfpghgff6gZgpgbgAgJgYgOfzgf
fsfzgSgVgLf4gYgAf6fyg5glf3gcfff2fngfgCfWf5f0fnfqgTgTfvgcgkgTgBgMghgOf6gZfwftgKgRgQfqf9fmfjfugsgTfzgOfkfygBgLgAf/f4f4fvfrgigTf9gggRgGf6gagegSfngX
fxfxgMgLgbf2f9f0f0feg2gRfpgUfgfqfygcgDf6gNf6fqfwgKgaf3gogQgVfwgfgjggfhglfvf0gXgOgQfrf4f0fqf/gxgVf1gWfrfyfqgif8f/fXfmflfvgmgHgAgYgeghfxgVgTgSfvgM
gEflgRgNgYf4f6f9f7f1gmgefzgPfsfxfngRgHf1f6f3fbf0gVgLf4gcgPgFfwgZgUgLflgffvfvgTgSgqf5f0fzftf9gygNfqgYfrftf3gJf6ftfyf0f3fggJgYgDgZgegKfxgNgngegCgn
f4gBgTgNgjgAfyftfrgAgZgtfkgPfwfmfdgaf6fqgPfqfoffgNgff8gZgLgKf0gHgZgJgDgkgFfwgXgdgffsf+f+f6fugdgXgBgMfrfxf8g0fxfxf+f2fif+gigJf1gggUgRfrghgVgPf1gZ
f0fsgagQgNfngafwfugUgwgWf/gJfgf8fmgJfYfzfyf9frfcgVgNfmgXf2gQf5gXgigFfqgNfyfugWgSf7fsgYfvflf6hAglf7gVfzfrf2gWfzf0gCgNgAffgSgUf0gogOgTfugXgUgTfwgK
fxf0gIgXgMfugHfvf2gFgwgofggWfkfxfxgUf9fvfrf8fsfigXf/f3glgdgZf6gcgagOfhgcfzfygQgJgFflgIfqfyfwg/f/fkgVfogBf2gbf0fsfuf2fnf0gagHf4gggQgDf4gagTgnf0gG
f1fsgSgCgaf0gCftf6gMgvgpfqgSfrfzfugXf6gHf4fufgfdgBgcfygbf7gIfxf7gXgHgDgIfqfugdgLgffuf9fgf2gFghgcfjf8fdf4fsgMgFf7flf0ftf4gRgWf2gFgXf8fzgGgTgSfqgb
fzf6gegEgVfsfxfvfvf5gXgXfugKfsfmfmgUgAfwgAfofvfmgkgbf0gwgSgUfvgLgSgpf8gnfqfzgUgRgkfuf1f1frgSghgXf2gRfbgKf9g0gNgEfSfxfuflgGgpf2gbf6gKf1gRgKgIgIgr
f3f1gYgLgnf2gkfmf5gBgMgbgBgCftf1figlfsfzfqf4fkfegXgUf7gPgNgKf7gUgOgIfigiftf2gSgPgWftggfufwgAgagMfmgSf1fsf2gEfmfsf3fzfjflgUgPf5ghgLgcfmgagWgJfzgR
fqfygcgSgPgAf0fmfsf0gigTftgVfkfmf1gLf1gFfnf0fgfrgOgLfyghgcgLfygRgWgNfngVfuf7gOgCgVfxgOfmfngHg3gPfYgUfjgEf6gOgCf2fif0f0fzgigOf1gTgggWf8gcgOgQf3gf
fsfrgOgHgif2gBfZfwgAgigSfbgWfkf4fxgcf1fvf+f8f0fegZgRf5gRgGgcfxgjgSgkf8gVfwftgEgCgdf8gTfgfsgDgngVf/glfgf2fqf5f4fpfzf8fsf1gPgWfpgfgXgDfsgbgcgdf+gY
fvgCgZgBgLf2gKfufqgDgsgIfogTftf1fhghfofhfgf9fif5gdghf0gegbgUf/gYgXgqf9gcf8gCgagIgRfygBf1fqgIgqgKfygPfaftf5gNgBf5fffvf0f/gHgcfdgRgGgcfggdgWgBfwgx
fkfugSgQgVfsgYfyf2gNgagTfrgKfqf0flgWfwfxfof+fefWgWgMfogNgJgNf0gMgXgRfygRf6f1gWgVghfighfqfrf3gigYf/gifofxfogjfuf9fvfqftfbgYgPf9gLgRgSf6gQgRggf6gU
fqfhgfgNgZf+gIfwfyf+gpgTftgGfWfxfagGf5f2fsfuf4fsf8gMf8gTgGgIf4gfgRgVfngIfnfvgSgJgLfugOfxfwf+g1gWfmgJfwf5fjgVf6fwftfnfsfZgBgNfvgOgOgOfvgVgMgVf2gK
fmfigagMgTfwgJfvfogHgugOfjgZfgfpfcgWf2fugBftfnfpgFgSf5gRgYgGfzgPgIgYgFgUfufrgRgIgOfygDfmfrfrgmgYftgVfnfzfjgNf8f0fyfhfffjgcgWf5gWgKgDfogYgMgbf4gX
f2fvgSgOgAf4f3f2fvgHgggbfpgKfmfrfogOf7f9fYflf3f0gJgTfqgcgRgUf3gggTgAfzgXfzfvgMgPgMfygPfqfugCgRgIf3gQfpfnftgNfxf3fbfyfzfrgQgUfjgNgTgPfsgUgQf2f4gv
fJfugdgUgTf2gUfKfjgdgxgvf4gufIfbflgbfLfZe2ftfbfXgmgmfAgfgugbfggbgjgGfGgIfdfsgdgKgTfegYfkfugMgQgjfPgkfkfZfRgvfCfietflfOfagpgdfmgrgtgRfsgigqgfe5ge
fifOgegYgqfvgZfBfPfagXgWfaggfCfVfRgsfDfmfEfsfYfvg3gkfmgagvgRfegqgugafTgXe/figrgZgcfjgRfVfQf3gdgyfbgqfWfKfqggfSfaetfrfPfFgxg0fkgaghgefGgWgvg3fHgS
fDfcgqgjgsfVgRfJfcgbgNgifQgYfdfbfhgwfUfXfCfyfgfRg9gjfYgVgigQfVgjgjgYfOgWfDfgg0gggPfPgmfHfUgugqgvfFgnfTfWfZgsfHfRfjfXfRfmg3gXfygcgVgVfSgsgVgcfMgJ
fZfdgagpgZfqgjfLfogMglgpfaggfmfffjghfFfMe1fkfKfTg1gcfIgngogKfggmgfgrfYf9fbfpgegjgvfog0e2fVgZgsgifwglfyfpfugufIfke8fifYfNg5gpfggkgNgSfXgrgcgffZgR
fkfpgigYgPf7gdfffXf4gigufVgwfPfOfVgQfcfUfNfffWfGgqgUfigXgogofWgwgngafufqfZfvgrgngHfhgqfUfWgAgvgyfagaetfffUgcfBfPfFfafre3gwgQfMglg4glfXg3gqgOfpgY
fYfYgugjgQfQgDfdftgGgngsfkg2fNfMfogXfXfRezfEfofTgvgefQgngygefjgdgrgVf0gefYfogygdgrfcgJfbfSgOgpgcfAgZfNf0fggqfCfMfFfefjfCgngYfGgegsgofigmgtgifUgX
fZfSgqgkgVfcggfdfOfqgwgtf2gMfDfZfXgjfOfTfSfafdfdgegmffgOgtgVfrgdgtgnfag0fOfYgqgjg1fmgpfKflf6gsgifYgufafhf3gufufRfafnfRfNgcgrfsgOgYgifggggog3fpgR
fPfwgngZg1fjgSfVf6fvgigXfZgWfSfefugXflfYfYftfUfDgagsfRgcgngRfTglgeg9fogTfIfIg1ghgnfVgbfIfZgVgggsfmgdfUfNflgpfPfmfYfjfQfUgngkf8gdgfgdfYgdgxg7fzf9
e5fZglgcghfjgMfLfUgMgcg2figdfNfme4gTfjfDe9fMf2fFghgNfRgkg6ggflg3g3gZfmgMfJfgghgagFfRgefgfVf1gYgkfJggfLfjfKgofdfZfKfOflfLgugXfpgvgyghfggugkgxfugU
fgfkgrgjgAfVgAfAfFgHgvgnfLgefSfdfugqfGfPfAfjfSe6g3gzfmghgwgsflgjgrghfdgRfafkgrgogQfigIfWf1fvgfgufbgZfIfSfggyfLfcfVfZfZflgkgjfPgfgcgcfTgmgygcfegl
fQfjgugdgUfTgZfYfUgZgngnfQgjfQfKfjgafcfSfIflfQfqgqgXfXgRgmgSfigxgrgse9gNfMfjgmgVgzfxgWfGfYfvgngZfWgqfvfofyghfnfYfefPfafmgygxfkgqgrgbfSgrglgufSgY
fYfYg2gcgofcgOe+flfkgygfftgQfbfYfpg0fsfefQfmfRfWg1gbfLgZgegefWgqgUgufqgMfafWgrgegmfbgefef4gUgrgnfdgnfcfafggtfdfKfdfofQfhgbgvffgygQgjfpgdgtgyfQgG
fQfngWgpf+fSgPfefWgDgmgefyglfCfwfbgvfUfffYfifafagogRfIgfgwgnftgogrgdfmgFfJfYgTgkgZfZgSfcfjgGg5gifVgffMfrfggifafTe7fXfJe2g6ghfYgzgwgjfYgngpgSfigP
fXfkgYgxgXfPfufXfugRgpgpfXgme2fkfoglfnfQfCfkfRfdgngKfOgggugVflgmgoggfigBfffQgygggefagSfOf7gMgqg2ftghfXfbfsgye2fYfBfhfWfdg4gefUgagqgTfWghgegrfhgT
fpfrgugfgRfZgNfdfdf+gtgjfPgdfafZfNgqfLfTe6fkfNfPgwgUfcgfglgofkgngdgqfXgZfUfYgkgpgtfZgJfXfXfzgqgefSgpfTfYfkgufXfifQfle7fMgggkfigagygOfggnggggfUgO
fUfRgfgdgxfPgFfdf0gLgzgufdgpfYfpfZgjfefSfYfgfCfZgmgpfUgmgfgPfmg1glgffYgvfJfSg7gsgsfhgIfRfogDgkgYffgefafmftgrfrfYfAfcfTfKgRgZfmgbgagZfUgsgLg2flgB
fdfrgmgngrfpgTfnfegDgugifpgqfhfofRgkfafRfjfdfofOgdgffJgsgjgkfigngogPfzf9fXfHgbgfgVfaghfkfjgMhAgyfrgRfVfpfWgtfTfYfIfjfUfMgrgdfrg0g7gbfbgpgngPfigH
fWfmgegXgjfYgkfLfngAgsgqfRgYfSfqfbghfkfVfEfcfEfOhAgkfYghghgefoglgqgkfvgPfafogjgsgpfdgTfkfcgCgogvfTg4fHfqfagXfjfZfTfafWfPglgifdg1gkgZftghg0gffcgY
fsfkgigmgmfOgLfbfmf7gyggfbgcfafgfggrfKfdfFfgfRfSg3gofkgfgpgcfdgngkgqfrgefXfbgngfg4f/gAfffof6g2gxfUghfZfpfhgmfZfXfSfUfYfXgigbfcgogdgZfXgPg7gjfYgZ
fffngtgsglfrgVfcfUgHg4gLfXg0fafRfWgrfZfOfhfNfKfogXgYfhgfg0gUf5gygegpfpgdfffcgvgWgkfogUfTfif2ghgpfcgifmfffugYfbfVfYfqfRfbgggnfSg5gggsfPgkgigyf6gd
fcfdgeglgmf5gff2fvgAgWg9f8gofDfcfSgkfcfYfVf+fqfPgrgSfXgrg8gZfXgpgpghftf3fifZgxgggjfjgTfmfrgBg6gsftgdfEfQflgnfjfWfVfhfvfSgegOflgigwgWfsgsgugpfmf9
fbfygwgigrfdgSfbfVf6gygeffgrfRfefSgbfnfcfNfdfafEgvgrfvgugyglfigngmgrfhgSfdffgwgdguf4gRfafYgDgsgmfegVfUfcfTgvfnfMfNfYfcfPgoggfVgwgtgWfng5grgsfqgW
fWfmgTgTgrfpgKfifRgHgng1figZfcfZfigjfcfbfJfdfYfRgugjfcglgkgqfdgngigifogWfhftgpgqglfif8fffigIgpggfZgpfPfkfogcfTfefZfofHfbgXgTfegWgygbfbgxgygSfogY
fcfqgtgYgWfXfsfWfjf4g8grfqgmfofdfngWfpfVfpfefLflgvgxfTgdgggbfagQgigtfugRfPftgrghgifVfzflfsgGgqgwfYgTfgfVfvgofofWfUfZfNfkgZgtfWgggygrfigkgfghfygP
fJffgPgXgzfSgJfbfqf8gxgLfpgqflflfbglfxfdfifOfhfMgsg6fUgtgfgjfYglgrgefWf9foflg0gTg6fggrfsfwfOg2glfogjfZfUfVgkfffffafufWfjgdgYfZgngrgTfwgygsghfugb
fYfig+gUgofVgifYfifugegdfwgdfIfpfYgnfjfKfSfffkfPgnghfkgygigmfZgjgnglftgMfVfngrgegkfYgRfifUf5gfghfegcfefrfjgjfpfXfjfofNfbgpgcfqgvgsgkfWgpgugpfff8
fVffgggZgvfYgCfcfcf2gngsfZgofXflfegZfjfcfRfufefdgwggffg1gpgxffgwgogsfpgNfmfhgwgqgNfdgBfVfof/gfgsfxgjfRfkfkgNfjfYfZfafafmgbgYfQgjgighfUgjgeghftgN
fpfogjgmgNfMf2fefUgHgOgpf0gnfPfUfnggfWfVflfVfafcgkgofZg1glgYfigWhFgXf1gGfdfYgogogWfRf2fHfof5gighfig0fnfPf0gpfofmfjfSf3fQgigofcgpgygjfXgUgjgDfigJ
fHf6gygxglf7g1fOfWgCgcglflgtfrfdfogvf6fPfIfdfjfigrg+fZgxgtgUfigbgogcfSgLfbfygjglgxgOgsfjf/f4gdg/f6gyfNflfQghfJfdfkfWfgfrggg5fkhIgtgwfgg3gsgtfqgJ
fifugtgggiflgZfzfWf6gXg4f2gXfffsfYgyfhfdfQfwfTfagxgofkg/gqgSfngugwgXfygSfWffgrgkgufZgWfffjf/gpgTftgjfPfXffgcfufPfRfmfsfOg0glfYgZgUgUfhgogrgtfagP
fffngnghfxfUgGfafffsgggtflglfjfWfcgcfYfhfXfsfQfdglgnfugogcghfRgpgrgsfxf5fkfbgdgogjfXf5fdfxgRgtgnfigjf4fZfngSfbfce0fSfrfdgfg0figqgaglffgqglgbfLgL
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
]], "%s", "")
	assert(#packed == 55512, "evaluation network data is truncated")

	local at = 1
	local function nextWeight()
		local hi, lo = string.byte(packed, at, at + 1)
		at += 2
		return value[hi] * 64 + value[lo] - 2048
	end
	-- 36 weights as 12 vectors
	local function nextRow()
		local row = table.create(12)
		for k = 1, 12 do
			local x = nextWeight()
			local y = nextWeight()
			row[k] = create(x, y, nextWeight())
		end
		return row
	end

	local rows = table.create(768)
	for i = 1, 768 do
		rows[i] = nextRow()
	end
	local bias, outOwn, outOpp = nextRow(), nextRow(), nextRow()

	-- inputW / inputB[piece + 7][square]: the same feature seen from White's and Black's side
	local inputW, inputB = table.create(13), table.create(13)
	for piece = -6, 6 do
		if piece ~= 0 then
			local kind = (math.abs(piece) - 1) * 64
			local forW, forB = table.create(99, bias), table.create(99, bias)
			for rank = 0, 7 do
				for file = 0, 7 do
					local square = 22 + file + rank * 10
					forW[square] = rows[((piece > 0) and 0 or 384) + kind + rank * 8 + file + 1]
					forB[square] = rows[((piece < 0) and 0 or 384) + kind + (7 - rank) * 8 + file + 1]
				end
			end
			inputW[piece + 7], inputB[piece + 7] = forW, forB
		end
	end

	PureChess.Net = {
		inputW = inputW,
		inputB = inputB,
		bias = bias,
		outOwn = outOwn,
		outOpp = outOpp,
		outBias = -496,
		outScale = 210,
	}
end

-- ============================================================================

-- 2b. SEARCH CORE (PIECE LISTS, ADDITIVE HASHING, SMALL NEURAL EVALUATION)
-- ============================================================================
do
	local band, extract, rshift = bit32.band, bit32.extract, bit32.rshift
	local abs, floor, min, max, log = math.abs, math.floor, math.min, math.max, math.log
	local vclamp, vdot = vector.clamp, vector.dot
	local clock = os.clock

	local MATE, INF, MATE_BOUND, MAX_PLY = 30000, 32000, 29000, 60
	local MOVE_SPAN = 131072 -- list entries are score * MOVE_SPAN + move, so one number sorts and decodes
	local OFF = 0 / 0 -- NaN fails every comparison: off-board squares are never empty, own or enemy
	local START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

	-- Move layout: from + to * 128 + flag * 16384
	-- flag: 0 normal, 1 double push, 2 en passant, 3 castling, 4..7 promotion to N, B, R, Q
	local KNIGHT_DIRS = { -21, -19, -12, -8, 8, 12, 19, 21 }
	local BISHOP_DIRS = { -11, -9, 9, 11 }
	local ROOK_DIRS = { -10, -1, 1, 10 }
	local KING_DIRS = { -11, -10, -9, -1, 1, 9, 10, 11 }
	local PIECE_VALUE = { 100, 320, 330, 500, 950, 20000 }
	local PROMO_CHAR = { "n", "b", "r", "q" }
	local PIECE_ID = { p = 1, n = 2, b = 3, r = 4, q = 5, k = 6 }

	-- LINE_STEP / LINE_KIND are indexed by (target - origin + 78): the step along a shared line and
	-- the slider type that uses it (3 diagonal, 4 straight, 0 not aligned)
	local LINE_STEP, LINE_KIND = table.create(160, 0), table.create(160, 0)
	local KNIGHT_HIT = table.create(160, false)
	for _, d in ipairs(BISHOP_DIRS) do
		for k = 1, 7 do
			if abs(d * k) <= 77 then
				LINE_STEP[d * k + 78] = d
				LINE_KIND[d * k + 78] = 3
			end
		end
	end
	for _, d in ipairs(ROOK_DIRS) do
		for k = 1, 7 do
			LINE_STEP[d * k + 78] = d
			LINE_KIND[d * k + 78] = 4
		end
	end
	for _, d in ipairs(KNIGHT_DIRS) do
		KNIGHT_HIT[d + 78] = true
	end

	local CASTLE_KEEP = table.create(128, 15)
	CASTLE_KEEP[22], CASTLE_KEEP[26], CASTLE_KEEP[29] = 13, 12, 14
	CASTLE_KEEP[92], CASTLE_KEEP[96], CASTLE_KEEP[99] = 7, 3, 11

	-- Additive Zobrist keys: 47-bit integers, so a full position sum stays exact in a double
	local Z_PIECE, Z_CASTLE, Z_EP, Z_SIDE = {}, {}, {}, 0
	do
		local a, b = 12345, 67890
		local function nextRandom()
			a = a * 40014 % 2147483563
			b = b * 40692 % 2147483399
			local z = a - b
			return z < 1 and z + 2147483562 or z
		end
		local function nextKey()
			local hi = nextRandom() % 8388608
			return hi * 16777216 + nextRandom() % 16777216
		end
		for p = -6, 6 do
			local row = table.create(128, 0)
			Z_PIECE[p + 7] = row
			if p ~= 0 then
				for i = 0, 63 do
					row[22 + i % 8 + (i // 8) * 10] = nextKey()
				end
			end
		end
		for c = 0, 15 do
			Z_CASTLE[c + 1] = nextKey()
		end
		for f = 1, 8 do
			Z_EP[f] = nextKey()
		end
		Z_SIDE = nextKey()
	end

	local LMR = {}
	for d = 1, 63 do
		local row = table.create(63, 0)
		for m = 1, 63 do
			row[m] = floor(0.77 + log(d) * log(m) / 2.36)
		end
		LMR[d] = row
	end

	-- Board: signed pieces on a 10x12 mailbox plus one piece list per side ([1] king, [65] count)
	local sq = table.create(128, OFF)
	local slotOf = table.create(128, 0)
	local whites, blacks = table.create(65, 0), table.create(65, 0)

	-- Per-ply undo data and scratch lists (ply starts at 1 in the tables)
	local uMove, uPiece, uCap, uCapSq, uSlot = {}, {}, {}, {}, {}
	local capList, quietList, badList = {}, {}, {}
	local killer1, killer2, staticEval = {}, {}, {}
	for p = 1, MAX_PLY + 12 do
		uMove[p], uPiece[p], uCap[p], uCapSq[p], uSlot[p] = 0, 0, 0, 0, 0
		capList[p], quietList[p], badList[p] = table.create(64, 0), table.create(160, 0), table.create(32, 0)
		killer1[p], killer2[p], staticEval[p] = 0, 0, 0
	end

	local TT_SIZE = 131072
	local ttKey, ttMove = table.create(TT_SIZE, -1), table.create(TT_SIZE, 0)
	local ttScore, ttInfo = table.create(TT_SIZE, 0), table.create(TT_SIZE, 0) -- info = depth * 4 + bound (1 exact, 2 lower, 3 upper)
	local historyW, historyB = table.create(16384, 0), table.create(16384, 0)
	local counterMove = table.create(1792, 0)

	local gameKeys, rootIndex = {}, 1 -- position keys of the game so far, then of the current line
	local nodes, nextCheck, rootBest = 0, 0, 0
	local deadline, lastYield, cancelled = 0, 0, nil
	-- The board, stacks and counters above are shared and the search yields, so the newest call owns them
	local searchSerial = 0
	-- Forward pruning pays off only with depth behind it; a deliberately shallow request runs without it
	local selective = true
	local ABORT = {}

	function PureChess.clearTT()
		for i = 1, TT_SIZE do
			ttKey[i] = -1
		end
		for i = 1, 16384 do
			historyW[i], historyB[i] = 0, 0
		end
		for i = 1, 1792 do
			counterMove[i] = 0
		end
	end

	-- ------------------------------------------------------------------------
	-- Evaluation network: 768 inputs -> 36 x 2 perspectives -> 1, squared clipped ReLU.
	-- Weights are small integers, so 32-bit vector maths stays exact.
	-- ------------------------------------------------------------------------
	local NET = PureChess.Net
	local inputW, inputB = NET.inputW, NET.inputB
	local outOwn, outOpp, outBias, outScale = NET.outOwn, NET.outOpp, NET.outBias, NET.outScale
	local V_ZERO, V_ONE = vector.create(0, 0, 0), vector.create(181, 181, 181)
	local ownAccW, ownAccB, accW, accB, accReady = {}, {}, {}, {}, {}
	for p = 1, MAX_PLY + 12 do
		ownAccW[p], ownAccB[p] = table.create(12, V_ZERO), table.create(12, V_ZERO)
		accW[p], accB[p], accReady[p] = ownAccW[p], ownAccB[p], false
	end

	local function resetAccumulator()
		local w, b = ownAccW[1], ownAccB[1]
		for k = 1, 12 do
			w[k], b[k] = NET.bias[k], NET.bias[k]
		end
		for _, list in ipairs({ whites, blacks }) do
			for i = 1, list[65] do
				local s = list[i]
				local iw, ib = inputW[sq[s] + 7][s], inputB[sq[s] + 7][s]
				for k = 1, 12 do
					w[k] = w[k] + iw[k]
					b[k] = b[k] + ib[k]
				end
			end
		end
		accW[1], accB[1], accReady[1] = w, b, true
	end

	-- out = prev - x + y [- z [+ w]], written out because this runs once per evaluated position
	local function shift2(o, p, x, y)
		o[1] = p[1] - x[1] + y[1]
		o[2] = p[2] - x[2] + y[2]
		o[3] = p[3] - x[3] + y[3]
		o[4] = p[4] - x[4] + y[4]
		o[5] = p[5] - x[5] + y[5]
		o[6] = p[6] - x[6] + y[6]
		o[7] = p[7] - x[7] + y[7]
		o[8] = p[8] - x[8] + y[8]
		o[9] = p[9] - x[9] + y[9]
		o[10] = p[10] - x[10] + y[10]
		o[11] = p[11] - x[11] + y[11]
		o[12] = p[12] - x[12] + y[12]
	end
	local function shift3(o, p, x, y, z)
		o[1] = p[1] - x[1] + y[1] - z[1]
		o[2] = p[2] - x[2] + y[2] - z[2]
		o[3] = p[3] - x[3] + y[3] - z[3]
		o[4] = p[4] - x[4] + y[4] - z[4]
		o[5] = p[5] - x[5] + y[5] - z[5]
		o[6] = p[6] - x[6] + y[6] - z[6]
		o[7] = p[7] - x[7] + y[7] - z[7]
		o[8] = p[8] - x[8] + y[8] - z[8]
		o[9] = p[9] - x[9] + y[9] - z[9]
		o[10] = p[10] - x[10] + y[10] - z[10]
		o[11] = p[11] - x[11] + y[11] - z[11]
		o[12] = p[12] - x[12] + y[12] - z[12]
	end

	-- Bring the accumulator of `ply` up to date from the previous ply's move
	local function accumulate(ply)
		local prev = ply - 1
		if not accReady[prev] then
			accumulate(prev)
		end
		accReady[ply] = true
		local m = uMove[prev]
		if m == 0 then
			accW[ply], accB[ply] = accW[prev], accB[prev]
			return
		end
		local from, to, fl = band(m, 127), extract(m, 7, 7), rshift(m, 14)
		local pc, cap = uPiece[prev], uCap[prev]
		local np = pc
		if fl >= 4 then
			np = pc * (fl - 2)
		end
		local w, b, pw, pb = ownAccW[ply], ownAccB[ply], accW[prev], accB[prev]
		accW[ply], accB[ply] = w, b
		if cap ~= 0 then
			local cs = uCapSq[prev]
			shift3(w, pw, inputW[pc + 7][from], inputW[np + 7][to], inputW[cap + 7][cs])
			shift3(b, pb, inputB[pc + 7][from], inputB[np + 7][to], inputB[cap + 7][cs])
		else
			shift2(w, pw, inputW[pc + 7][from], inputW[np + 7][to])
			shift2(b, pb, inputB[pc + 7][from], inputB[np + 7][to])
			if fl == 3 then
				local rook = (pc > 0) and 11 or 3
				local rf, rt = to - 2, to + 1
				if to > from then
					rf, rt = to + 1, to - 1
				end
				shift2(w, w, inputW[rook][rf], inputW[rook][rt])
				shift2(b, b, inputB[rook][rf], inputB[rook][rt])
			end
		end
	end

	-- A lone king against mating material: steer it to the edge by hand, which the net learns poorly
	local function mopUp(side)
		local strong, weak, colour = whites, blacks, 1
		if whites[65] == 1 then
			strong, weak, colour = blacks, whites, -1
		end
		if weak[65] ~= 1 or strong[65] < 2 then
			return nil
		end
		local material = 0
		for i = 2, strong[65] do
			local t = abs(sq[strong[i]])
			if t == 1 then
				return nil
			end
			material += PIECE_VALUE[t]
		end
		if material < 500 then
			return nil
		end
		local wk, lk = strong[1] - 22, weak[1] - 22
		local wf, wr = wk % 10, wk // 10
		local lf, lr = lk % 10, lk // 10
		local fromCentre = max(3 - lf, lf - 4) + max(3 - lr, lr - 4)
		local apart = abs(wf - lf) + abs(wr - lr)
		return colour * side * (2000 + material + 20 * fromCentre + 8 * (14 - apart))
	end

	local function evaluate(side, ply)
		if whites[65] == 1 or blacks[65] == 1 then
			local driven = mopUp(side)
			if driven then
				return driven
			end
		end
		if not accReady[ply] then
			accumulate(ply)
		end
		local us, them = accW[ply], accB[ply]
		if side ~= 1 then
			us, them = them, us
		end
		local sum = 0
		for k = 1, 12 do
			local c = vclamp(us[k], V_ZERO, V_ONE)
			sum += vdot(c * c, outOwn[k])
			c = vclamp(them[k], V_ZERO, V_ONE)
			sum += vdot(c * c, outOpp[k])
		end
		local v = floor((floor(sum / 181) + outBias) * outScale / 11584)
		if v > 20000 then
			return 20000
		elseif v < -20000 then
			return -20000
		end
		return v
	end

	-- ------------------------------------------------------------------------
	-- Attacks, move generation, make / undo
	-- ------------------------------------------------------------------------
	local function isAttacked(target, by)
		local b = sq
		local kn = 2 * by
		for i = 1, 8 do
			if b[target + KNIGHT_DIRS[i]] == kn then
				return true
			end
		end
		for i = 1, 4 do
			local d = BISHOP_DIRS[i]
			local c = target + d
			local p = b[c]
			if p == 0 then
				repeat
					c += d
					p = b[c]
				until p ~= 0
				p = p * by
				if p == 3 or p == 5 then
					return true
				end
			else
				p = p * by
				if p == 3 or p == 5 or p == 6 or (p == 1 and d * by < 0) then
					return true
				end
			end
		end
		for i = 1, 4 do
			local d = ROOK_DIRS[i]
			local c = target + d
			local p = b[c]
			if p == 0 then
				repeat
					c += d
					p = b[c]
				until p ~= 0
				p = p * by
				if p == 4 or p == 5 then
					return true
				end
			else
				p = p * by
				if p == 4 or p == 5 or p == 6 then
					return true
				end
			end
		end
		return false
	end

	local function genCaptures(side, ep, out)
		local b, n = sq, 0
		local own = (side == 1) and whites or blacks
		local up = 10 * side
		for i = 1, own[65] do
			local from = own[i]
			local pt = b[from] * side
			if pt == 1 then
				local f = from + up
				local promotes = (from - 60.5) * side > 21
				for d = -1, 1, 2 do
					local t = f + d
					local v = -b[t] * side
					if v > 0 then
						local m = from + t * 128
						if promotes then
							out[n + 1] = (v + 5) * 16 * MOVE_SPAN + m + 114688
							out[n + 2] = v * 16 * MOVE_SPAN + m + 65536
							n += 2
						else
							n += 1
							out[n] = (v * 16 - 1) * MOVE_SPAN + m
						end
					elseif t == ep then
						n += 1
						out[n] = 15 * MOVE_SPAN + from + t * 128 + 32768
					end
				end
				if promotes and b[f] == 0 then
					out[n + 1] = 80 * MOVE_SPAN + from + f * 128 + 114688
					out[n + 2] = 8 * MOVE_SPAN + from + f * 128 + 65536
					n += 2
				end
			elseif pt == 2 or pt == 6 then
				local dirs = (pt == 2) and KNIGHT_DIRS or KING_DIRS
				for k = 1, 8 do
					local t = from + dirs[k]
					local v = -b[t] * side
					if v > 0 then
						n += 1
						out[n] = (v * 16 - pt) * MOVE_SPAN + from + t * 128
					end
				end
			else
				if pt ~= 4 then
					for k = 1, 4 do
						local d = BISHOP_DIRS[k]
						local t = from + d
						local v = b[t]
						while v == 0 do
							t += d
							v = b[t]
						end
						v = -v * side
						if v > 0 then
							n += 1
							out[n] = (v * 16 - pt) * MOVE_SPAN + from + t * 128
						end
					end
				end
				if pt ~= 3 then
					for k = 1, 4 do
						local d = ROOK_DIRS[k]
						local t = from + d
						local v = b[t]
						while v == 0 do
							t += d
							v = b[t]
						end
						v = -v * side
						if v > 0 then
							n += 1
							out[n] = (v * 16 - pt) * MOVE_SPAN + from + t * 128
						end
					end
				end
			end
		end
		return n
	end

	local function genQuiets(side, castle, inCheck, history, out)
		local b, n = sq, 0
		local own = (side == 1) and whites or blacks
		for i = 1, own[65] do
			local from = own[i]
			local pt = b[from] * side
			if pt == 1 then
				local t = from + 10 * side
				local rel = (from - 60.5) * side
				if b[t] == 0 and rel <= 21 then
					local m = from + t * 128
					n += 1
					out[n] = history[m] * MOVE_SPAN + m
					if rel < -21 then
						t += 10 * side
						if b[t] == 0 then
							m = from + t * 128
							n += 1
							out[n] = history[m] * MOVE_SPAN + m + 16384
						end
					end
				end
			elseif pt == 2 or pt == 6 then
				local dirs = (pt == 2) and KNIGHT_DIRS or KING_DIRS
				for k = 1, 8 do
					local t = from + dirs[k]
					if b[t] == 0 then
						local m = from + t * 128
						n += 1
						out[n] = history[m] * MOVE_SPAN + m
					end
				end
				if pt == 6 and castle ~= 0 and not inCheck then
					local bits = (side == 1) and castle or rshift(castle, 2)
					if band(bits, 1) ~= 0 and b[from + 1] == 0 and b[from + 2] == 0 and not isAttacked(from + 1, -side) then
						local m = from + (from + 2) * 128
						n += 1
						out[n] = history[m] * MOVE_SPAN + m + 49152
					end
					if band(bits, 2) ~= 0 and b[from - 1] == 0 and b[from - 2] == 0 and b[from - 3] == 0 and not isAttacked(from - 1, -side) then
						local m = from + (from - 2) * 128
						n += 1
						out[n] = history[m] * MOVE_SPAN + m + 49152
					end
				end
			else
				if pt ~= 4 then
					for k = 1, 4 do
						local d = BISHOP_DIRS[k]
						local t = from + d
						while b[t] == 0 do
							local m = from + t * 128
							n += 1
							out[n] = history[m] * MOVE_SPAN + m
							t += d
						end
					end
				end
				if pt ~= 3 then
					for k = 1, 4 do
						local d = ROOK_DIRS[k]
						local t = from + d
						while b[t] == 0 do
							local m = from + t * 128
							n += 1
							out[n] = history[m] * MOVE_SPAN + m
							t += d
						end
					end
				end
			end
		end
		return n
	end

	local function undoMove(m, side, ply)
		local b = sq
		local from, to, fl = band(m, 127), extract(m, 7, 7), rshift(m, 14)
		local own, opp = whites, blacks
		if side ~= 1 then
			own, opp = blacks, whites
		end
		if fl == 3 then
			local rf, rt = to - 2, to + 1
			if to > from then
				rf, rt = to + 1, to - 1
			end
			local k = slotOf[rt]
			b[rf] = b[rt]
			b[rt] = 0
			own[k] = rf
			slotOf[rf] = k
		end
		local i = slotOf[to]
		b[to] = 0
		b[from] = uPiece[ply]
		own[i] = from
		slotOf[from] = i
		local cap = uCap[ply]
		if cap ~= 0 then
			local n = opp[65] + 1
			local cs, j = uCapSq[ply], uSlot[ply]
			opp[65] = n
			slotOf[opp[n]] = n
			opp[j] = cs
			slotOf[cs] = j
			b[cs] = cap
		end
	end

	-- Plays a pseudo-legal move. Returns the new key, en passant square, castling rights and
	-- whether the opponent is in check, or nil (move taken back) when it leaves the own king hanging.
	local function makeMove(m, side, ply, key, ep, castle, inCheck)
		local b = sq
		local from, to, fl = band(m, 127), extract(m, 7, 7), rshift(m, 14)
		local own, opp = whites, blacks
		if side ~= 1 then
			own, opp = blacks, whites
		end
		local pc = b[from]
		local cs = to
		if fl == 2 then
			cs = to - 10 * side
		end
		local cap = b[cs]
		if cap ~= 0 then
			local j, n = slotOf[cs], opp[65]
			local last = opp[n]
			opp[j] = last
			slotOf[last] = j
			opp[65] = n - 1
			uSlot[ply] = j
			if fl == 2 then
				b[cs] = 0
			end
		end
		local np = pc
		if fl >= 4 then
			np = pc * (fl - 2)
		end
		local i = slotOf[from]
		b[from] = 0
		b[to] = np
		own[i] = to
		slotOf[to] = i
		uMove[ply], uPiece[ply], uCap[ply], uCapSq[ply] = m, pc, cap, cs
		accReady[ply + 1] = false

		local nk = key + side * Z_SIDE - Z_PIECE[pc + 7][from] + Z_PIECE[np + 7][to]
		if fl == 3 then
			local rf, rt = to - 2, to + 1
			if to > from then
				rf, rt = to + 1, to - 1
			end
			local k = slotOf[rf]
			b[rt] = b[rf]
			b[rf] = 0
			own[k] = rt
			slotOf[rt] = k
			local zr = Z_PIECE[4 * side + 7]
			nk += zr[rt] - zr[rf]
		end

		-- Own king safe? Only a piece that stood on a line with the king can uncover an attack
		local king = own[1]
		if inCheck or i == 1 or fl == 2 then
			if isAttacked(king, -side) then
				undoMove(m, side, ply)
				return nil
			end
		else
			local d = from - king + 78
			local kind = LINE_KIND[d]
			if kind ~= 0 then
				local step = LINE_STEP[d]
				local c = king + step
				local p = b[c]
				while p == 0 do
					c += step
					p = b[c]
				end
				p = -p * side
				if p == kind or p == 5 then
					undoMove(m, side, ply)
					return nil
				end
			end
		end

		if cap ~= 0 then
			nk -= Z_PIECE[cap + 7][cs]
		end
		if ep ~= 0 then
			nk -= Z_EP[(ep - 2) % 10 + 1]
		end
		local nep = 0
		if fl == 1 and (b[to - 1] == -side or b[to + 1] == -side) then
			nep = from + 10 * side
			nk += Z_EP[(nep - 2) % 10 + 1]
		end
		if castle ~= 0 then
			local kept = band(castle, CASTLE_KEEP[from], CASTLE_KEEP[to])
			if kept ~= castle then
				nk += Z_CASTLE[kept + 1] - Z_CASTLE[castle + 1]
				castle = kept
			end
		end

		-- Does it give check? Direct attack from the new square, or a line opened behind the piece
		local target = opp[1]
		if fl == 2 or fl == 3 then
			return nk, nep, castle, isAttacked(target, side)
		end
		local pt = np * side
		local d = target - to
		if pt == 1 then
			d = d * side
			if d == 9 or d == 11 then
				return nk, nep, castle, true
			end
		elseif pt == 2 then
			if KNIGHT_HIT[d + 78] then
				return nk, nep, castle, true
			end
		elseif pt ~= 6 then
			local kind = LINE_KIND[d + 78]
			if kind ~= 0 and (pt == kind or pt == 5) then
				local step = LINE_STEP[d + 78]
				local c = to + step
				while b[c] == 0 do
					c += step
				end
				if c == target then
					return nk, nep, castle, true
				end
			end
		end
		d = from - target + 78
		local kind = LINE_KIND[d]
		if kind ~= 0 then
			local step = LINE_STEP[d]
			local c = target + step
			local p = b[c]
			while p == 0 do
				c += step
				p = b[c]
			end
			p = p * side
			return nk, nep, castle, p == kind or p == 5
		end
		return nk, nep, castle, false
	end

	-- ------------------------------------------------------------------------
	-- Static exchange evaluation
	-- ------------------------------------------------------------------------
	local lvaSquare = 0
	local function leastAttacker(to, side)
		local b = sq
		local c = to - 10 * side - 1
		if b[c] == side then
			lvaSquare = c
			return 1
		end
		if b[c + 2] == side then
			lvaSquare = c + 2
			return 1
		end
		for i = 1, 8 do
			c = to + KNIGHT_DIRS[i]
			if b[c] == 2 * side then
				lvaSquare = c
				return 2
			end
		end
		local best = 9
		for i = 1, 4 do
			local d = BISHOP_DIRS[i]
			c = to + d
			local p = b[c]
			local adjacent = p ~= 0
			while p == 0 do
				c += d
				p = b[c]
			end
			p = p * side
			if (p == 3 or p == 5 or (p == 6 and adjacent)) and p < best then
				best = p
				lvaSquare = c
			end
		end
		if best == 3 then
			return 3
		end
		for i = 1, 4 do
			local d = ROOK_DIRS[i]
			c = to + d
			local p = b[c]
			local adjacent = p ~= 0
			while p == 0 do
				c += d
				p = b[c]
			end
			p = p * side
			if (p == 4 or p == 5 or (p == 6 and adjacent)) and p < best then
				best = p
				lvaSquare = c
			end
		end
		return best == 9 and 0 or best
	end

	local seeSq, seePc = table.create(34, 0), table.create(34, 0)
	-- True when the exchange started by capture `m` nets at least `threshold`
	local function exchangeAtLeast(m, side, threshold)
		local b = sq
		local from, to, fl = band(m, 127), extract(m, 7, 7), rshift(m, 14)
		if fl >= 3 then
			return true
		end
		local gain = -threshold
		if fl == 2 then
			gain += 100
		elseif b[to] ~= 0 then
			gain += PIECE_VALUE[abs(b[to])]
		end
		if gain < 0 then
			return false
		end
		gain = PIECE_VALUE[abs(b[from])] - gain
		if gain <= 0 then
			return true
		end
		local n = 1
		seeSq[1], seePc[1] = from, b[from]
		b[from] = 0
		if fl == 2 then
			local cs = to - 10 * side
			n = 2
			seeSq[2], seePc[2] = cs, b[cs]
			b[cs] = 0
		end
		local mover, winning = -side, true
		while true do
			local t = leastAttacker(to, mover)
			if t == 0 then
				break
			end
			local s = lvaSquare
			if t == 6 then
				if leastAttacker(to, -mover) == 0 then
					winning = not winning
				end
				break
			end
			winning = not winning
			gain = PIECE_VALUE[t] - gain
			if gain < (winning and 1 or 0) then
				break
			end
			n += 1
			seeSq[n], seePc[n] = s, b[s]
			b[s] = 0
			mover = -mover
		end
		for i = n, 1, -1 do
			b[seeSq[i]] = seePc[i]
		end
		return winning
	end

	-- ------------------------------------------------------------------------
	-- Search
	-- ------------------------------------------------------------------------
	local function checkStop()
		nextCheck = nodes + 128
		if cancelled and cancelled() then
			error(ABORT, 0)
		end
		local now = clock()
		if now >= deadline then
			error(ABORT, 0)
		end
		if now - lastYield >= 0.012 then
			local serial = searchSerial
			task.wait()
			if serial ~= searchSerial then
				error(ABORT, 0) -- a newer search took over while this one slept
			end
			lastYield = clock()
			if lastYield >= deadline or (cancelled and cancelled()) then
				error(ABORT, 0)
			end
		end
	end

	-- Moves the best remaining entry to position i and returns its move
	local function pickNext(list, i, n)
		local top, at = list[i], i
		for j = i + 1, n do
			local v = list[j]
			if v > top then
				top, at = v, j
			end
		end
		if at ~= i then
			list[at] = list[i]
			list[i] = top
		end
		return band(top, 131071)
	end

	local function qsearch(alpha, beta, ply, side, key, ep, castle, inCheck)
		nodes += 1
		if nodes >= nextCheck then
			checkStop()
		end
		local slot = key % TT_SIZE + 1
		local hashMove = 0
		if ttKey[slot] == key then
			local sc, bound = ttScore[slot], band(ttInfo[slot], 3)
			if sc > MATE_BOUND then
				sc -= ply - 1
			elseif sc < -MATE_BOUND then
				sc += ply - 1
			end
			hashMove = ttMove[slot]
			if beta - alpha == 1 and (bound == 1 or (bound == 2 and sc >= beta) or (bound == 3 and sc <= alpha)) then
				return sc
			end
		end
		local best, stand, alpha0, bestMove = -MATE + ply - 1, 0, alpha, 0
		if not inCheck then
			stand = evaluate(side, ply)
			if stand >= beta or ply > MAX_PLY then
				return stand
			end
			best = stand
			if stand > alpha then
				alpha = stand
			end
		elseif ply > MAX_PLY then
			return evaluate(side, ply)
		end

		local list = capList[ply]
		local n = genCaptures(side, ep, list)
		if inCheck then
			local quiets = quietList[ply]
			local count = genQuiets(side, castle, true, (side == 1) and historyW or historyB, quiets)
			for i = 1, count do
				list[n + i] = quiets[i] - 13107200000
			end
			n += count
		end
		if hashMove ~= 0 then
			for i = 1, n do
				if band(list[i], 131071) == hashMove then
					list[i] = 65536000000 + hashMove
					break
				end
			end
		end
		local b = sq
		for i = 1, n do
			local m = pickNext(list, i, n)
			local fl = rshift(m, 14)
			local try = true
			if not inCheck then
				if fl == 4 then
					try = false
				elseif fl < 4 then
					local victim = 100
					if fl ~= 2 then
						victim = PIECE_VALUE[abs(b[extract(m, 7, 7)])]
					end
					local reach = stand + victim + 150
					if reach <= alpha then
						if reach > best then
							best = reach
						end
						try = false
					elseif fl == 0 then
						local attacker = abs(b[band(m, 127)])
						if victim < PIECE_VALUE[attacker] and attacker ~= 6 and not exchangeAtLeast(m, side, 0) then
							try = false
						end
					end
				end
			end
			if try then
				local nk, nep, nc, check = makeMove(m, side, ply, key, ep, castle, inCheck)
				if nk then
					local v = -qsearch(-beta, -alpha, ply + 1, -side, nk, nep, nc, check)
					undoMove(m, side, ply)
					if v > best then
						best = v
						if v > alpha then
							alpha = v
							bestMove = m
							if v >= beta then
								break
							end
						end
					end
				end
			end
		end
		if ttKey[slot] ~= key or ttInfo[slot] < 4 then
			local sc = best
			if sc > MATE_BOUND then
				sc += ply - 1
			elseif sc < -MATE_BOUND then
				sc -= ply - 1
			end
			ttKey[slot], ttMove[slot], ttScore[slot] = key, bestMove, sc
			ttInfo[slot] = (best >= beta) and 2 or ((best > alpha0) and 1 or 3)
		end
		return best
	end

	local function hasPieces(side)
		local own = (side == 1) and whites or blacks
		for i = 2, own[65] do
			if sq[own[i]] ~= side then
				return true
			end
		end
		return false
	end

	local function search(depth, alpha, beta, ply, side, key, ep, castle, half, inCheck, allowNull, prevMove)
		if ply > 1 then
			if half >= 4 then
				if half >= 100 then
					return 0
				end
				local at = rootIndex + ply - 1
				for i = at - 4, max(1, at - half), -2 do
					if gameKeys[i] == key then
						return 0
					end
				end
			end
			if alpha < -MATE + ply - 1 then
				alpha = -MATE + ply - 1
			end
			if beta > MATE - ply then
				beta = MATE - ply
			end
			if alpha >= beta then
				return alpha
			end
		end
		if inCheck then
			depth += 1
		end
		if depth <= 0 then
			return qsearch(alpha, beta, ply, side, key, ep, castle, inCheck)
		end
		nodes += 1
		if nodes >= nextCheck then
			checkStop()
		end
		if ply > MAX_PLY then
			return evaluate(side, ply)
		end

		local pvNode = beta - alpha > 1
		local slot = key % TT_SIZE + 1
		local hashMove = 0
		if ttKey[slot] == key then
			hashMove = ttMove[slot]
			local info = ttInfo[slot]
			if ply > 1 and not pvNode and rshift(info, 2) >= depth then
				local sc, bound = ttScore[slot], band(info, 3)
				if sc > MATE_BOUND then
					sc -= ply - 1
				elseif sc < -MATE_BOUND then
					sc += ply - 1
				end
				if bound == 1 or (bound == 2 and sc >= beta) or (bound == 3 and sc <= alpha) then
					return sc
				end
			end
		end
		if ply == 1 and rootBest ~= 0 then
			hashMove = rootBest
		end

		local eval, improving = -INF, false
		if not inCheck then
			eval = evaluate(side, ply)
			improving = ply >= 3 and eval > staticEval[ply - 2]
		end
		staticEval[ply] = eval

		if selective and not pvNode and not inCheck and beta < MATE_BOUND and beta > -MATE_BOUND then
			if depth <= 6 and eval - 75 * (improving and depth - 1 or depth) >= beta then
				return eval
			end
			if depth <= 2 and eval + 250 * depth < alpha then
				local v = qsearch(alpha, beta, ply, side, key, ep, castle, false)
				if v < alpha then
					return v
				end
			end
			if allowNull and depth >= 3 and eval >= beta and hasPieces(side) then
				local r = 3 + depth // 4 + min(3, (eval - beta) // 200)
				local nk = key + side * Z_SIDE
				if ep ~= 0 then
					nk -= Z_EP[(ep - 2) % 10 + 1]
				end
				gameKeys[rootIndex + ply] = nk
				uMove[ply] = 0
				accReady[ply + 1] = false
				local v = -search(depth - 1 - r, -beta, -beta + 1, ply + 1, -side, nk, 0, castle, 0, false, false, 0)
				if v >= beta then
					return v > MATE_BOUND and beta or v
				end
			end
		end
		if selective and depth >= 4 and hashMove == 0 then
			depth -= 1
		end

		local b = sq
		local history = (side == 1) and historyW or historyB
		local caps, quiets, bad = capList[ply], quietList[ply], badList[ply]
		local k1, k2 = killer1[ply], killer2[ply]
		local counter = (prevMove ~= 0) and counterMove[prevMove] or 0
		local best, bestMove, alpha0 = -INF, 0, alpha
		local legal, quietsTried, badCount, quietAt = 0, 0, 0, 0
		local stage, i, n = 0, 0, -1
		local skipQuiets = false
		local prunable = selective and ply > 1 and not inCheck

		-- Stages: 0 hash move, 1 winning captures, 2 quiet moves, 3 losing captures
		while true do
			local m, quiet = 0, false
			if stage == 0 then
				stage = 1
				if hashMove == 0 or not (b[band(hashMove, 127)] * side > 0) then
					continue
				end
				m = hashMove
				local fl = rshift(m, 14)
				quiet = fl < 4 and fl ~= 2 and b[extract(m, 7, 7)] == 0
			elseif stage == 1 then
				if n < 0 then
					n = genCaptures(side, ep, caps)
					i = 0
				end
				if i >= n then
					stage, n = 2, -1
					continue
				end
				i += 1
				m = pickNext(caps, i, n)
				if m == hashMove then
					continue
				end
				if m < 32768 then
					local attacker = abs(b[band(m, 127)])
					if attacker ~= 6 and PIECE_VALUE[abs(b[extract(m, 7, 7)])] < PIECE_VALUE[attacker] and not exchangeAtLeast(m, side, 0) then
						badCount += 1
						bad[badCount] = m
						continue
					end
				end
			elseif stage == 2 then
				if skipQuiets then
					stage, i = 3, 0
					continue
				end
				if n < 0 then
					n = genQuiets(side, castle, inCheck, history, quiets)
					i = 0
					if k1 ~= 0 or counter ~= 0 then
						for j = 1, n do
							local x = band(quiets[j], 131071)
							if x == k1 then
								quiets[j] = 3932160000 + x
							elseif x == k2 then
								quiets[j] = 3801088000 + x
							elseif x == counter then
								quiets[j] = 3670016000 + x
							end
						end
					end
				end
				if i >= n then
					stage, quietAt, i = 3, i, 0
					continue
				end
				i += 1
				quietAt = i
				m = pickNext(quiets, i, n)
				if m == hashMove then
					continue
				end
				quiet = true
			else
				if i >= badCount then
					break
				end
				i += 1
				m = bad[i]
			end

			if prunable and best > -MATE_BOUND then
				if quiet then
					if depth <= 5 and (quietsTried >= (3 + depth * depth) // (improving and 1 or 2) or eval + 100 + 85 * depth <= alpha) then
						skipQuiets = true
						continue
					end
				elseif stage == 3 and depth <= 4 and not exchangeAtLeast(m, side, -100 * depth) then
					continue
				end
			end
			if quiet then
				quietsTried += 1
			end

			local nk, nep, nc, check = makeMove(m, side, ply, key, ep, castle, inCheck)
			if not nk then
				continue
			end
			legal += 1
			gameKeys[rootIndex + ply] = nk
			local pc = uPiece[ply]
			local nhalf = half + 1
			if uCap[ply] ~= 0 or pc == side then
				nhalf = 0
			end
			local nd = depth - 1
			local tag = (pc + 7) * 128 + extract(m, 7, 7)
			local v
			if legal == 1 then
				v = -search(nd, -beta, -alpha, ply + 1, -side, nk, nep, nc, nhalf, check, true, tag)
			else
				local r = 0
				if selective and quiet and depth >= 3 and legal > 3 and not inCheck then
					r = LMR[min(depth, 63)][min(legal, 63)] - history[band(m, 16383)] // 4096
					if pvNode then
						r -= 1
					end
					if check then
						r -= 1
					end
					if not improving then
						r += 1
					end
					if m == k1 or m == k2 then
						r -= 1
					end
					if r > nd - 1 then
						r = nd - 1
					end
					if r < 0 then
						r = 0
					end
				end
				v = -search(nd - r, -alpha - 1, -alpha, ply + 1, -side, nk, nep, nc, nhalf, check, true, tag)
				if v > alpha and r > 0 then
					v = -search(nd, -alpha - 1, -alpha, ply + 1, -side, nk, nep, nc, nhalf, check, true, tag)
				end
				if v > alpha and v < beta then
					v = -search(nd, -beta, -alpha, ply + 1, -side, nk, nep, nc, nhalf, check, true, tag)
				end
			end
			undoMove(m, side, ply)

			if v > best then
				best = v
				if v > alpha then
					alpha = v
					bestMove = m
					if ply == 1 then
						rootBest = m
					end
					if v >= beta then
						if quiet then
							if m ~= k1 then
								killer2[ply], killer1[ply] = k1, m
							end
							if prevMove ~= 0 then
								counterMove[prevMove] = m
							end
							local bonus = min(16 * depth * depth, 1200)
							local at = band(m, 16383)
							local old = history[at]
							history[at] = old + bonus - (old * bonus) // 8192
							if stage == 2 then
								for j = 1, quietAt - 1 do
									at = band(quiets[j], 16383)
									old = history[at]
									history[at] = old - bonus - (old * bonus) // 8192
								end
							end
						end
						break
					end
				end
			end
		end -- continue target

		if legal == 0 then
			return inCheck and (-MATE + ply - 1) or 0
		end
		local sc = best
		if sc > MATE_BOUND then
			sc += ply - 1
		elseif sc < -MATE_BOUND then
			sc -= ply - 1
		end
		ttKey[slot], ttMove[slot], ttScore[slot] = key, (bestMove ~= 0) and bestMove or hashMove, sc
		ttInfo[slot] = depth * 4 + ((best >= beta) and 2 or ((best > alpha0) and 1 or 3))
		return best
	end

	-- ------------------------------------------------------------------------
	-- Root
	-- ------------------------------------------------------------------------
	local function positionKey(side, ep, castle)
		local key = Z_CASTLE[castle + 1]
		for _, list in ipairs({ whites, blacks }) do
			for i = 1, list[65] do
				key += Z_PIECE[sq[list[i]] + 7][list[i]]
			end
		end
		if side == -1 then
			key += Z_SIDE
		end
		if ep ~= 0 then
			key += Z_EP[(ep - 2) % 10 + 1]
		end
		return key
	end

	-- Loads a FEN and returns side, en passant square, castling rights, halfmove clock and key
	local function setPosition(fen)
		local parts = string.split(fen, " ")
		for i = 1, 128 do
			sq[i] = OFF
		end
		local file, rank = 0, 7
		for r = 0, 7 do
			for f = 0, 7 do
				sq[22 + f + r * 10] = 0
			end
		end
		for ch in string.gmatch(parts[1], ".") do
			if ch == "/" then
				file, rank = 0, rank - 1
			elseif tonumber(ch) then
				file += tonumber(ch)
			else
				local low = string.lower(ch)
				local id = PIECE_ID[low]
				if id and file <= 7 and rank >= 0 then -- variant FENs can carry extra symbols
					sq[22 + file + rank * 10] = (ch == low) and -id or id
				end
				file += 1
			end
		end
		whites[65], blacks[65] = 0, 0
		for t = 6, 1, -1 do
			for i = 0, 63 do
				local s = 22 + i % 8 + (i // 8) * 10
				if abs(sq[s]) == t then
					local list = (sq[s] > 0) and whites or blacks
					local n = list[65] + 1
					list[65], list[n], slotOf[s] = n, s, n
				end
			end
		end
		if whites[65] == 0 or blacks[65] == 0 or sq[whites[1]] ~= 6 or sq[blacks[1]] ~= -6
			or (whites[65] > 1 and sq[whites[2]] == 6) or (blacks[65] > 1 and sq[blacks[2]] == -6) then
			return nil -- the search needs exactly one king per side
		end
		local side = (parts[2] == "b") and -1 or 1
		local cs, castle = parts[3] or "-", 0
		if string.find(cs, "K", 1, true) and sq[26] == 6 and sq[29] == 4 then castle += 1 end
		if string.find(cs, "Q", 1, true) and sq[26] == 6 and sq[22] == 4 then castle += 2 end
		if string.find(cs, "k", 1, true) and sq[96] == -6 and sq[99] == -4 then castle += 4 end
		if string.find(cs, "q", 1, true) and sq[96] == -6 and sq[92] == -4 then castle += 8 end
		local ep = PureChess.algToSq(parts[4]) or 0
		if ep ~= 0 and sq[ep - 10 * side - 1] ~= side and sq[ep - 10 * side + 1] ~= side then
			ep = 0 -- only kept when a capture is possible, so transpositions share one key
		end
		return side, ep, castle, tonumber(parts[5]) or 0, positionKey(side, ep, castle)
	end

	local function moveToUci(m)
		local promo = PROMO_CHAR[rshift(m, 14) - 3] or ""
		return PureChess.sqToAlg(band(m, 127)) .. PureChess.sqToAlg(extract(m, 7, 7)) .. promo
	end

	local function findMove(uci, side, ep, castle, inCheck)
		local caps, quiets = capList[1], quietList[1]
		for i = 1, genCaptures(side, ep, caps) do
			local m = band(caps[i], 131071)
			if moveToUci(m) == uci then
				return m
			end
		end
		for i = 1, genQuiets(side, castle, inCheck, historyW, quiets) do
			local m = band(quiets[i], 131071)
			if moveToUci(m) == uci then
				return m
			end
		end
		return nil
	end

	-- Replays the game so repetitions of earlier positions are seen. Returns how many keys were
	-- stored, or 0 when the move list does not lead to the searched position.
	local function loadGameKeys(ucis, targetKey)
		local side, ep, castle, _, key = setPosition(START_FEN)
		local inCheck = false
		gameKeys[1] = key
		for i = 1, #ucis do
			local m = findMove(ucis[i], side, ep, castle, inCheck)
			if not m then
				return 0
			end
			key, ep, castle, inCheck = makeMove(m, side, 1, key, ep, castle, inCheck)
			if not key then
				return 0
			end
			side = -side
			gameKeys[i + 1] = key
		end
		return key == targetKey and #ucis or 0
	end

	-- Follows hash moves from the searched position
	local function principalVariation(fen, firstMove, length)
		local side, ep, castle, _, key = setPosition(fen)
		local inCheck = isAttacked(((side == 1) and whites or blacks)[1], -side)
		local pv, m = {}, firstMove
		while m and #pv < length do
			local uci = moveToUci(m)
			if findMove(uci, side, ep, castle, inCheck) ~= m then
				break
			end
			local nk
			nk, ep, castle, inCheck = makeMove(m, side, 1, key, ep, castle, inCheck)
			if not nk then
				break
			end
			pv[#pv + 1] = uci
			key, side = nk, -side
			local slot = key % TT_SIZE + 1
			m = (ttKey[slot] == key and ttMove[slot] ~= 0) and ttMove[slot] or nil
		end
		return pv
	end

	function PureChess.search(fen, maxDepth, timeBudget, cancelFn, recentUcis)
		local t0 = clock()
		local board = PureChess.new(fen)
		local booked = PureChess.bookMove(board, fen)
		if booked then
			return booked
		end
		local legalRoot = board:legalMoves()
		if #legalRoot == 0 then
			return nil
		end

		searchSerial += 1
		local serial = searchSerial
		local side, ep, castle, half, key = setPosition(fen)
		if not side then
			return nil
		end
		local played = 0
		if type(recentUcis) == "table" and #recentUcis > 0 and half > 0 then
			played = loadGameKeys(recentUcis, key)
			setPosition(fen)
		end
		rootIndex = played + 1
		gameKeys[rootIndex] = key
		local inCheck = isAttacked(((side == 1) and whites or blacks)[1], -side)
		resetAccumulator()

		for i = 1, 16384 do
			historyW[i] = historyW[i] // 2
			historyB[i] = historyB[i] // 2
		end
		for p = 1, MAX_PLY + 12 do
			killer1[p], killer2[p] = 0, 0
		end
		nodes, nextCheck, rootBest = 0, 128, 0
		cancelled, lastYield, deadline = cancelFn, t0, t0 + (timeBudget or 0.55)

		local bestMove, bestScore, reached = 0, 0, 0
		local limit = math.clamp(maxDepth or 24, 1, 40)
		selective = limit > 3
		if #legalRoot == 1 then
			limit = min(limit, 2)
		end
		for d = 1, limit do
			local lo, hi, width = -INF, INF, 25
			if d >= 4 and abs(bestScore) < MATE_BOUND then
				lo, hi = bestScore - width, bestScore + width
			end
			local ok, v
			while true do
				ok, v = pcall(search, d, lo, hi, 1, side, key, ep, castle, half, inCheck, false, 0)
				if not ok then
					break
				elseif v <= lo and lo > -INF then
					hi = (lo + hi) // 2
					width *= 2
					lo = (width > 500) and -INF or v - width
				elseif v >= hi and hi < INF then
					width *= 2
					hi = (width > 500) and INF or v + width
				else
					break
				end
			end
			if not ok and v ~= ABORT then
				error(v, 0)
			end
			if serial ~= searchSerial then
				break -- superseded: rootBest and the board now belong to the newer search
			end
			if rootBest ~= 0 then
				bestMove = rootBest
			end
			if not ok then
				break
			end
			bestScore, reached = v, d
			if abs(v) > MATE_BOUND and MATE - abs(v) <= d then
				break
			end
		end

		local bestUci = (bestMove ~= 0) and moveToUci(bestMove) or PureChess.moveToUci(legalRoot[1])
		local pv = (bestMove ~= 0 and serial == searchSerial) and principalVariation(fen, bestMove, 6) or { bestUci }
		local whiteScore = bestScore * side
		local mateVal = nil
		if abs(whiteScore) > MATE_BOUND then
			local movesToMate = max(1, (MATE - abs(whiteScore) + 1) // 2)
			mateVal = (whiteScore > 0) and movesToMate or -movesToMate
		end
		return {
			best = bestUci,
			ponder = pv[2],
			evalCp = whiteScore,
			mate = mateVal,
			depth = max(reached, 1),
			nodes = nodes,
			ms = floor((clock() - t0) * 1000),
			pv = pv,
			san = board:moveToSan(board:moveFromUci(bestUci)),
			source = "Luau",
		}
	end
end

-- ============================================================================

-- 3. HYBRID ENGINE ROUTER (TIMEOUT-SAFE STOCKFISH + PONDER PREFETCH + LUAU)
-- ============================================================================
local function fen4Key(fen)
	local p = string.split(fen, " ")
	return table.concat({ p[1] or "", p[2] or "w", p[3] or "-", p[4] or "-" }, " ")
end

local function fenCacheKey(fen, modeGroup)
	return fen4Key(fen) .. "|" .. modeGroup
end

local function cachePut(key, val)
	if not ClientCtx.Cache[key] then
		table.insert(ClientCtx.CacheOrder, key)
		if #ClientCtx.CacheOrder > ClientCtx.CacheMax then
			local old = table.remove(ClientCtx.CacheOrder, 1)
			ClientCtx.Cache[old] = nil
		end
	end
	ClientCtx.Cache[key] = val
end

local function countFenPieces(fen)
	if type(fen) ~= "string" then
		return 32
	end
	local sp = string.find(fen, " ", 1, true)
	local boardPart = sp and string.sub(fen, 1, sp - 1) or fen
	local total = 0
	for i = 1, #boardPart do
		local b = string.byte(boardPart, i)
		if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
			total += 1
		end
	end
	return total
end

local function getLiveClockMs(session, color)
	if not session or not session.clocks or not color then
		return nil
	end
	if type(session.clockFor) == "function" then
		local ok, ms = pcall(session.clockFor, session, color, workspace:GetServerTimeNow())
		if ok and type(ms) == "number" then
			return ms
		end
	end
	return session.clocks[color]
end

local function resolveSessionTimeControl(sess)
	if not sess then
		return nil, 0
	end
	local tc = sess.tc
	local tcStr = nil
	if type(tc) == "string" then
		tcStr = tc
	elseif type(tc) == "table" then
		local rawBase = tonumber(tc.baseMs or tc.initialMs)
		local rawInc = tonumber(tc.incMs) or 0
		if rawBase and rawBase >= 10000 then
			return rawBase, rawInc
		end
		local baseSec = tonumber(tc.base or tc.initial or tc.seconds)
		if baseSec and baseSec > 0 then
			local bMs = (baseSec >= 10000) and baseSec or (baseSec * 1000)
			local iSec = tonumber(tc.inc or tc.increment) or 0
			local iMs = (iSec >= 1000) and iSec or (iSec * 1000)
			return bMs, iMs
		end
		tcStr = (type(tc.id) == "string" and tc.id) or (type(tc.name) == "string" and tc.name) or nil
	end
	if type(tcStr) == "string" then
		local mStr, iStr = string.match(tcStr, "(%d+%.?%d*)%+(%d+%.?%d*)")
		if mStr then
			local mins = tonumber(mStr)
			local incS = tonumber(iStr) or 0
			if mins and mins > 0 then
				return math.floor(mins * 60000 + 0.5), math.floor(incS * 1000 + 0.5)
			end
		end
	end
	local ply = (type(sess.ucis) == "table") and #sess.ucis or 0
	if ply <= 1 and sess.clocks then
		local cMax = math.max(tonumber(sess.clocks[1]) or 0, tonumber(sess.clocks[-1]) or 0)
		if cMax >= 10000 then
			return cMax, 0
		end
	end
	return nil, 0
end

local function cancelPrefetchState()
	ClientCtx.PrefetchGen += 1
	ClientCtx.PrefetchKey = ""
	ClientCtx.PrefetchFen4 = ""
	ClientCtx.PrefetchDone = nil
end

local function isStockfishSource(src)
	return src == "VpsSF" or src == "Stockfish" or src == "LocalSF"
end

local function enrichMoveInfo(fen, res)
	if not res or type(res.best) ~= "string" or #res.best < 4 then
		return nil
	end
	local board = PureChess.new(fen)
	local m = board:moveFromUci(res.best)
	if not m then
		return nil
	end
	res.fromSq = PureChess.algToIndex64(string.sub(res.best, 1, 2))
	res.toSq = PureChess.algToIndex64(string.sub(res.best, 3, 4))
	local promoCh = string.lower(string.sub(res.best, 5, 5))
	local promoMap = { q = 5, r = 4, b = 3, n = 2 }
	res.promo = promoMap[promoCh] or 0
	res.promoChar = promoCh ~= "" and string.upper(promoCh) or nil
	res.san = res.san or board:moveToSan(m)
	res.isCapture = (type(res.san) == "string" and string.find(res.san, "x", 1, true) ~= nil)

	if type(res.ponder) == "string" and #res.ponder >= 4 then
		res.ponderFrom = PureChess.algToIndex64(string.sub(res.ponder, 1, 2))
		res.ponderTo = PureChess.algToIndex64(string.sub(res.ponder, 3, 4))
	else
		res.ponderFrom = nil
		res.ponderTo = nil
	end
	return res
end

-- Non-blocking HTTP request with hard timeout + cancel check (prevents Stockfish hangs!)
local function httpRequestWithTimeout(opts, timeoutSec, cancelFn)
	if type(httpRequest) ~= "function" then
		return false, "no_http"
	end
	local box = { done = false, ok = false, res = nil }
	task.spawn(function()
		local ok, res = pcall(httpRequest, opts)
		box.ok = ok
		box.res = res
		box.done = true
	end)
	local deadline = os.clock() + (timeoutSec or 2.6)
	while not box.done do
		if (not ClientCtx.Alive) or (cancelFn and cancelFn()) then
			return false, "cancelled"
		end
		if os.clock() >= deadline then
			return false, "timeout"
		end
		task.wait(0.03)
	end
	return box.ok, box.res
end

local function hasVpsConfigured()
	return type(CONFIG.VpsApiUrl) == "string" and string.match(CONFIG.VpsApiUrl, "^https?://.+") ~= nil
end

local function queryVpsStockfish(fen, depth, movetimeMs, multipv, timeoutSec, cancelFn, reqOpts)
	if type(httpRequest) ~= "function" then
		return nil, "no_http"
	end
	if not hasVpsConfigured() then
		return nil, "no_vps"
	end
	if os.clock() < ClientCtx.VpsCooldownUntil then
		return nil, "vps_cooldown"
	end
	local isSpeculative = (type(reqOpts) == "table" and reqOpts.speculative == true)
	local noPenalty = isSpeculative or (type(reqOpts) == "table" and reqOpts.noPenalty == true)

	local base = string.gsub(CONFIG.VpsApiUrl, "/+$", "")
	local d = math.clamp(depth or 15, 1, 22)
	local mt = math.clamp(math.floor(movetimeMs or 280), 0, 3000)
	local mpv = math.clamp(math.floor(multipv or 1), 1, 3)
	local t0 = os.clock()
	local url = base .. "/eval?fen=" .. HttpService:UrlEncode(fen) .. "&depth=" .. tostring(d) .. "&multipv=" .. tostring(mpv)
	if mt > 0 then
		url = url .. "&movetime=" .. tostring(mt)
	end
	if isSpeculative then
		url = url .. "&speculative=1"
	end
	local headers = { ["Accept"] = "application/json" }
	if type(CONFIG.VpsApiKey) == "string" and CONFIG.VpsApiKey ~= "" then
		headers["X-Api-Key"] = CONFIG.VpsApiKey
	end

	local ok, res = httpRequestWithTimeout({
		Url = url,
		Method = "GET",
		Headers = headers,
	}, timeoutSec or 2.0, cancelFn)
	local ms = math.floor((os.clock() - t0) * 1000)

	if res == "cancelled" then
		return nil, "cancelled"
	end
	if not ok or type(res) ~= "table" or not res.Success or res.StatusCode ~= 200 then
		if not noPenalty then
			ClientCtx.VpsFailStreak += 1
			if ClientCtx.VpsFailStreak >= 2 then
				ClientCtx.VpsCooldownUntil = os.clock() + 12
			end
		end
		return nil, tostring(res)
	end
	local dok, data = pcall(HttpService.JSONDecode, HttpService, res.Body or "")
	if not dok or type(data) ~= "table" or data.success ~= true then
		if dok and type(data) == "table" and data.preempted == true then
			return nil, "preempted"
		end
		if not noPenalty then
			ClientCtx.VpsFailStreak += 1
			if ClientCtx.VpsFailStreak >= 2 then
				ClientCtx.VpsCooldownUntil = os.clock() + 12
			end
		end
		return nil, "bad_json"
	end
	local bestUci = (type(data.best) == "string" and #data.best >= 4) and data.best
		or string.match(tostring(data.bestmove or ""), "bestmove%s+([a-h][1-8][a-h][1-8][qrbn]?)")
	if not bestUci then
		return nil, "no_move"
	end
	if not noPenalty then
		ClientCtx.VpsFailStreak = 0
		ClientCtx.VpsCooldownUntil = 0
	end

	local ponderUci = (type(data.ponder) == "string" and #data.ponder >= 4) and data.ponder
		or string.match(tostring(data.bestmove or ""), "ponder%s+([a-h][1-8][a-h][1-8][qrbn]?)")
	local pv = {}
	if type(data.pv) == "table" and #data.pv > 0 then
		for i = 1, math.min(#data.pv, 6) do
			pv[i] = tostring(data.pv[i])
		end
	elseif type(data.continuation) == "string" then
		for mv in string.gmatch(data.continuation, "%S+") do
			pv[#pv + 1] = mv
			if #pv >= 6 then break end
		end
	end
	if #pv == 0 then pv[1] = bestUci end
	if not ponderUci and pv[2] then ponderUci = pv[2] end

	local mateVal = tonumber(data.mate)
	local evalCp = tonumber(data.evalCp)
	if not evalCp then
		local evPawns = tonumber(data.evaluation)
		evalCp = evPawns and math.floor(evPawns * 100 + 0.5) or (mateVal and (mateVal > 0 and 29000 or -29000) or 0)
	end
	local engName = (type(data.engine) == "string" and data.engine ~= "") and data.engine or "Stockfish 19"

	local lines = nil
	if type(data.lines) == "table" and #data.lines >= 1 then
		lines = {}
		for i = 1, math.min(#data.lines, 3) do
			local ln = data.lines[i]
			if type(ln) == "table" and type(ln.best) == "string" and #ln.best >= 4 then
				local lpv = {}
				if type(ln.pv) == "table" then
					for j = 1, math.min(#ln.pv, 6) do
						lpv[j] = tostring(ln.pv[j])
					end
				end
				if #lpv == 0 then lpv[1] = ln.best end
				table.insert(lines, {
					rank = tonumber(ln.rank) or i,
					best = ln.best,
					ponder = (type(ln.ponder) == "string" and #ln.ponder >= 4) and ln.ponder or lpv[2],
					evalCp = tonumber(ln.evalCp) or 0,
					mate = tonumber(ln.mate),
					depth = tonumber(ln.depth) or d,
					pv = lpv,
				})
			end
		end
	end

	return enrichMoveInfo(fen, {
		best = bestUci,
		ponder = ponderUci,
		evalCp = evalCp,
		mate = mateVal,
		depth = tonumber(data.depth) or d,
		ms = ms,
		pv = pv,
		lines = lines,
		pvGapCp = tonumber(data.pvGapCp),
		multipv = tonumber(data.multipv) or (lines and #lines or 1),
		source = "VpsSF",
		engineName = engName,
	})
end

local function queryStockfishOnline(fen, depth, timeoutSec, cancelFn)
	if type(httpRequest) ~= "function" then
		return nil, "no_http"
	end
	if os.clock() < ClientCtx.SfCooldownUntil then
		return nil, "cooldown"
	end
	local d = math.clamp(depth or 12, 1, 15)
	local t0 = os.clock()
	local url = "https://stockfish.online/api/s/v2.php?fen=" .. HttpService:UrlEncode(fen) .. "&depth=" .. tostring(d)
	local ok, res = httpRequestWithTimeout({
		Url = url,
		Method = "GET",
		Headers = { ["Accept"] = "application/json" },
	}, timeoutSec or 2.4, cancelFn)
	local ms = math.floor((os.clock() - t0) * 1000)

	if res == "cancelled" then
		return nil, "cancelled"
	end
	if not ok or type(res) ~= "table" or not res.Success or res.StatusCode ~= 200 then
		ClientCtx.SfFailStreak += 1
		if ClientCtx.SfFailStreak >= 2 then
			ClientCtx.SfCooldownUntil = os.clock() + 15
		end
		return nil, tostring(res)
	end
	local dok, data = pcall(HttpService.JSONDecode, HttpService, res.Body or "")
	if not dok or type(data) ~= "table" or data.success ~= true then
		ClientCtx.SfFailStreak += 1
		if ClientCtx.SfFailStreak >= 2 then
			ClientCtx.SfCooldownUntil = os.clock() + 12
		end
		return nil, "bad_json"
	end
	local bestStr = tostring(data.bestmove or "")
	local bestUci = string.match(bestStr, "bestmove%s+([a-h][1-8][a-h][1-8][qrbn]?)")
	if not bestUci then
		return nil, "no_move"
	end
	ClientCtx.SfFailStreak = 0
	ClientCtx.SfCooldownUntil = 0

	local ponderUci = string.match(bestStr, "ponder%s+([a-h][1-8][a-h][1-8][qrbn]?)")
	local pv = {}
	if type(data.continuation) == "string" then
		for mv in string.gmatch(data.continuation, "%S+") do
			pv[#pv + 1] = mv
			if #pv >= 6 then break end
		end
	end
	if #pv == 0 then pv[1] = bestUci end
	if not ponderUci and pv[2] then ponderUci = pv[2] end

	local mateVal = tonumber(data.mate)
	local evalCp = tonumber(data.evaluation)
	evalCp = evalCp and math.floor(evalCp * 100 + 0.5) or (mateVal and (mateVal > 0 and 29000 or -29000) or 0)

	return enrichMoveInfo(fen, {
		best = bestUci,
		ponder = ponderUci,
		evalCp = evalCp,
		mate = mateVal,
		depth = d,
		ms = ms,
		pv = pv,
		source = "Stockfish",
	})
end

local function queryLocalWs(fen, depth, cancelFn)
	if not wsLibrary or type(wsLibrary.connect) ~= "function" then
		return nil, "no_ws"
	end
	local t0 = os.clock()
	local ok, ws = pcall(wsLibrary.connect, CONFIG.LocalWsUrl)
	if not ok or not ws then
		return nil, "ws_connect_fail"
	end
	local result = nil
	local conn = ws.OnMessage:Connect(function(msg)
		local dok, d = pcall(HttpService.JSONDecode, HttpService, msg)
		if dok and type(d) == "table" and (d.best or d.move or d.bestmove) then
			result = d
		end
	end)
	pcall(ws.Send, ws, HttpService:JSONEncode({ fen = fen, depth = depth }))
	local dl = os.clock() + 2.5
	while not result and os.clock() < dl and ClientCtx.Alive do
		if cancelFn and cancelFn() then break end
		task.wait(0.02)
	end
	pcall(function() conn:Disconnect() end)
	pcall(function() ws:Close() end)
	if not result then
		return nil, "ws_timeout"
	end
	local bestUci = result.best or result.move or string.match(tostring(result.bestmove or ""), "([a-h][1-8][a-h][1-8][qrbn]?)")
	return enrichMoveInfo(fen, {
		best = bestUci,
		ponder = result.ponder,
		evalCp = tonumber(result.evalCp) or (tonumber(result.eval) and math.floor(tonumber(result.eval) * 100) or 0),
		mate = tonumber(result.mate),
		depth = tonumber(result.depth) or depth,
		ms = math.floor((os.clock() - t0) * 1000),
		pv = type(result.pv) == "table" and result.pv or { bestUci },
		source = "LocalSF",
	})
end

-- GM Move Shaper + Dynamic Auto-Adapt Strength:
-- Selects authentic GM/Master moves from MultiPV 2/3 with proportional thresholds and eval-floor guards.
-- Automatically escalates strength against sharp/engine opponents or worse positions, and de-escalates smoothly when winning.
local GM_STYLE_PROFILES = {
	SuperGM = { openGap = 25, midGap = 26, winGap = 45, endGap = 18, p2Close = 0.36, p3Close = 0.09, p2Med = 0.20, openW = { 56, 30, 14 } },
	GM = { openGap = 38, midGap = 52, winGap = 78, endGap = 30, p2Close = 0.50, p3Close = 0.16, p2Med = 0.34, openW = { 44, 34, 22 } },
	Master = { openGap = 52, midGap = 85, winGap = 115, endGap = 48, p2Close = 0.58, p3Close = 0.24, p2Med = 0.42, openW = { 36, 36, 28 } },
}
local STYLE_TIERS = { "Master", "GM", "SuperGM", "Full" }
local STYLE_TO_TIER = { Master = 1, GM = 2, SuperGM = 3, Full = 4 }

local function isEdgePawnPush(uci)
	return uci == "a2a3" or uci == "a2a4" or uci == "h2h3" or uci == "h2h4"
		or uci == "a7a6" or uci == "a7a5" or uci == "h7h6" or uci == "h7h5"
end

local function getEffectivePlayStyle(session, turbo, suspect, evalOverride, allowCommit)
	local userStyle = CONFIG.PlayStyle or "GM"
	local baseTier = STYLE_TO_TIER[userStyle] or 2
	if userStyle == "Full" or not session or session.kind ~= "online" then
		return userStyle, false
	end
	-- During an armed Auto-Farm controlled-loss game, suppress AutoAdapt / Turbo escalation
	if ClientCtx.Farm.throwArmed and CONFIG.AutoFarm then
		return userStyle, false
	end

	local o = ClientCtx.Opp
	if turbo or o.engineDetected or suspect then
		if allowCommit and CONFIG.AutoAdapt then
			o.adaptTier = 4
			o.lastAdaptPly = (type(session.ucis) == "table") and #session.ucis or 0
		end
		return "Full", (CONFIG.AutoAdapt == true)
	end

	if not CONFIG.AutoAdapt then
		return userStyle, false
	end

	local rate = (o.checked > 0) and (o.hits / o.checked) or 0
	local myEval = (evalOverride ~= nil) and evalOverride or o.lastEvalForMe
	local curTier = math.max(baseTier, o.adaptTier or baseTier)
	local desiredTier = baseTier

	if (o.checked >= 4 and rate >= 0.70) or (myEval ~= nil and myEval <= -150) then
		desiredTier = 4
	elseif (o.checked >= 3 and rate >= 0.60) or (myEval ~= nil and myEval <= -60) then
		desiredTier = math.min(4, baseTier + 1)
	end

	local nextTier = curTier
	if myEval ~= nil and myEval >= 200 and not o.engineDetected and not o.suspect and not turbo then
		nextTier = math.max(baseTier, curTier - 1)
	elseif desiredTier > curTier then
		nextTier = desiredTier
	end

	if allowCommit then
		local curPly = (type(session.ucis) == "table") and #session.ucis or 0
		if o.lastAdaptPly ~= curPly or nextTier > (o.adaptTier or baseTier) then
			o.adaptTier = nextTier
			o.lastAdaptPly = curPly
		else
			nextTier = math.max(baseTier, o.adaptTier or baseTier)
		end
	end

	local effStyle = STYLE_TIERS[nextTier] or userStyle
	return effStyle, (effStyle ~= userStyle)
end

-- Shared Query Profile between live solvePosition and launchPonderPrefetch so (depth, movetime, multipv) match identically
local function computeQueryProfile(session, turbo, suspect)
	local myMs = (session and session.myColor) and getLiveClockMs(session, session.myColor) or nil
	local vpsReady = hasVpsConfigured() and os.clock() >= ClientCtx.VpsCooldownUntil
	local effStyle, isAdapted = getEffectivePlayStyle(session, turbo, suspect, nil, false)
	local baseMs = (session and session.kind == "online") and ClientCtx.Opp.baseMs or nil
	local isBullet1 = (baseMs ~= nil and baseMs <= 65000)

	local sfDepth = CONFIG.StockfishDepth
	local wantMultiPv = 1
	if vpsReady
		and not turbo
		and not suspect
		and not (ClientCtx.Opp.engineDetected and not ClientCtx.Opp.spectatorPaused)
		and effStyle ~= "Full"
		and session
		and (session.kind == "online" or session.kind == "bot")
	then
		if isBullet1 or (myMs and myMs < 12000) then
			wantMultiPv = 1
		elseif myMs and myMs < 25000 then
			wantMultiPv = 2
		else
			wantMultiPv = 3
		end
	end

	local vpsMoveTime = turbo and 95 or (suspect and 120 or (wantMultiPv == 3 and 300 or (wantMultiPv == 2 and 90 or 220)))
	local vpsTimeout = turbo and 1.25 or 2.0
	local sfTimeout = turbo and 0.90 or 1.50 -- post-VPS Cloud fallback timeout (aligned below Watchdog #1)
	local sfStandaloneTimeout = turbo and 1.35 or 2.40
	local luauTime = turbo and 0.24 or CONFIG.LuauTimeBudget
	local lowClockSwitch = false

	if turbo then
		sfDepth = math.min(sfDepth, vpsReady and 16 or 11)
	elseif suspect then
		sfDepth = math.min(sfDepth, vpsReady and 16 or 12)
	end

	if myMs and session and session.kind == "online" then
		local luauCutMs = vpsReady and 8000 or 15000
		if myMs < luauCutMs and CONFIG.EngineMode == "Hybrid" then
			lowClockSwitch = true
			luauTime = 0.16
		elseif myMs < 25000 then
			if wantMultiPv == 2 then
				vpsMoveTime = math.min(vpsMoveTime, 90)
				vpsTimeout = math.min(vpsTimeout, 1.05)
			else
				vpsMoveTime = math.min(vpsMoveTime, 75)
				vpsTimeout = math.min(vpsTimeout, 1.00)
			end
			sfDepth = math.min(sfDepth, vpsReady and 14 or 10)
			sfTimeout = math.min(sfTimeout, 0.90)
			sfStandaloneTimeout = math.min(sfStandaloneTimeout, 1.25)
			luauTime = math.min(luauTime, 0.22)
		elseif myMs < 40000 then
			vpsMoveTime = math.min(vpsMoveTime, 150)
			sfDepth = math.min(sfDepth, vpsReady and 15 or 11)
		end
	end

	local cacheGroup = (wantMultiPv >= 3) and "sf3" or ((wantMultiPv == 2) and "sf2" or "sf")
	return {
		myMs = myMs,
		vpsReady = vpsReady,
		sfDepth = sfDepth,
		wantMultiPv = wantMultiPv,
		vpsMoveTime = vpsMoveTime,
		vpsTimeout = vpsTimeout,
		sfTimeout = sfTimeout,
		sfStandaloneTimeout = sfStandaloneTimeout,
		luauTime = luauTime,
		lowClockSwitch = lowClockSwitch,
		cacheGroup = cacheGroup,
		effStyle = effStyle,
		isAdapted = isAdapted,
	}
end

local function lookupSfCache(f4, wantMultiPv, anyForLowClock)
	if anyForLowClock or wantMultiPv <= 1 then
		return ClientCtx.Cache[f4 .. "|sf"] or ClientCtx.Cache[f4 .. "|sf2"] or ClientCtx.Cache[f4 .. "|sf3"]
	elseif wantMultiPv == 2 then
		return ClientCtx.Cache[f4 .. "|sf2"] or ClientCtx.Cache[f4 .. "|sf3"]
	end
	return ClientCtx.Cache[f4 .. "|sf3"]
end

local function deriveResultCacheGroup(res)
	if not res then
		return "luau"
	end
	if res.source == "VpsSF" then
		local mpv = tonumber(res.multipv) or (type(res.lines) == "table" and #res.lines or 1)
		if mpv >= 3 then return "sf3" end
		if mpv == 2 then return "sf2" end
		return "sf"
	elseif res.source == "Stockfish" or res.source == "LocalSF" then
		return "sf"
	end
	return "luau"
end

local function applyGmMoveShaper(fen, session, rawRes, turbo, suspect)
	if not rawRes then
		return nil
	end
	local out = table.clone(rawRes)
	if not session or (session.kind ~= "online" and session.kind ~= "bot") then
		return out
	end
	if session.myColor ~= nil and not session:isMyTurn() then
		return out
	end

	local fenParts = string.split(fen, " ")
	local side = (fenParts[2] == "b") and -1 or 1
	local pv1 = (type(rawRes.lines) == "table" and rawRes.lines[1]) or nil
	local rawTopCp = (pv1 and pv1.evalCp) or rawRes.evalCp or 0
	local myEval1 = rawTopCp * side

	local effStyle, isAdapted = getEffectivePlayStyle(session, turbo, suspect, myEval1, true)
	local baseName = (rawRes.source == "VpsSF") and ((rawRes.engineName or "Stockfish 19") .. " VPS")
		or (rawRes.engineLabel or rawRes.source or "Stockfish")

	local prof = GM_STYLE_PROFILES[effStyle]
	if not prof or turbo or ClientCtx.Opp.engineDetected or suspect then
		if isAdapted and rawRes.source == "VpsSF" then
			out.gmRank = 1
			out.gmLossCp = 0
			out.engineLabel = string.format("%s · Auto→Full (PV1)", baseName)
			out.engineKind = (turbo or ClientCtx.Opp.engineDetected) and "turbo" or "vpssf"
		end
		return out
	end

	if type(rawRes.lines) ~= "table" or #rawRes.lines < 2 or not pv1 then
		if isAdapted and rawRes.source == "VpsSF" then
			out.engineLabel = string.format("%s · Auto→%s (PV1)", baseName, effStyle)
		end
		return out
	end

	if pv1.mate ~= nil then
		-- Never deviate from forced mate sequences
		out.gmRank = 1
		out.gmLossCp = 0
		out.engineLabel = isAdapted and string.format("%s · Auto→%s (PV1)", baseName, effStyle)
			or string.format("%s · %s (PV1)", baseName, effStyle)
		out.engineKind = "gm"
		return out
	end

	local ply = (type(session.ucis) == "table") and #session.ucis or 0
	local totalPieces = countFenPieces(fen)

	local function getGap(ln)
		if not ln or ln.mate ~= nil then
			return 99999
		end
		return math.max(0, myEval1 - ((ln.evalCp or 0) * side))
	end

	-- Eval-floor guard: wider GM/Master gaps never throw away a clearly winning game or blunder into a lost position
	local function isSafeCandidate(ln)
		if not ln or ln.mate ~= nil then
			return false
		end
		local candEval = (ln.evalCp or 0) * side
		if myEval1 >= 150 and candEval < 60 then
			return false
		end
		if myEval1 >= -60 and candEval < -160 then
			return false
		end
		return true
	end

	local pv2 = rawRes.lines[2]
	local pv3 = rawRes.lines[3]
	local gap2 = getGap(pv2)
	local gap3 = getGap(pv3)
	local picked = pv1
	local pickedGap = 0

	if ply <= 7 then
		-- Opening repertoire diversity (e4/d4/Nf3/c4, Sicilian/e5/Caro-Kann/etc.)
		local cands = { { ln = pv1, w = prof.openW[1], g = 0 } }
		if pv2 and gap2 <= prof.openGap and isSafeCandidate(pv2) then
			table.insert(cands, { ln = pv2, w = prof.openW[2], g = gap2 })
		end
		if pv3 and gap3 <= prof.openGap and isSafeCandidate(pv3) then
			table.insert(cands, { ln = pv3, w = prof.openW[3], g = gap3 })
		end
		local totalW = 0
		for _, c in ipairs(cands) do totalW += c.w end
		local roll = math.random() * totalW
		local acc = 0
		for _, c in ipairs(cands) do
			acc += c.w
			if roll <= acc then
				picked = c.ln
				pickedGap = c.g
				break
			end
		end
	else
		local maxGap = (totalPieces <= (CONFIG.EndgamePieces or 10)) and prof.endGap
			or ((myEval1 >= 180) and prof.winGap or prof.midGap)
		if myEval1 < -120 then
			-- Tighten precision while defending so we don't collapse
			maxGap = math.max(10, math.floor(maxGap * 0.5))
		end

		local closeCut = math.max(6, math.floor(maxGap * 0.40))
		local medCut = math.max(closeCut + 2, math.floor(maxGap * 0.72))

		if pv2 and gap2 <= maxGap and isSafeCandidate(pv2) then
			local r = math.random()
			local edgeBonus = (gap2 <= closeCut and isEdgePawnPush(pv1.best) and not isEdgePawnPush(pv2.best)) and 0.16 or 0
			local pv3Ok = pv3 and isSafeCandidate(pv3)
			if gap2 <= closeCut then
				local p3 = (pv3Ok and gap3 <= math.min(maxGap, medCut)) and prof.p3Close or 0
				local p2 = math.min(0.70, prof.p2Close + edgeBonus)
				if r < p3 then
					picked, pickedGap = pv3, gap3
				elseif r < p3 + p2 then
					picked, pickedGap = pv2, gap2
				end
			elseif gap2 <= medCut then
				local p3 = (pv3Ok and gap3 <= maxGap) and (prof.p3Close * 0.55) or 0
				local p2 = math.min(0.56, prof.p2Med + edgeBonus)
				if r < p3 then
					picked, pickedGap = pv3, gap3
				elseif r < p3 + p2 then
					picked, pickedGap = pv2, gap2
				end
			else
				if r < (prof.p2Med * 0.55) then
					picked, pickedGap = pv2, gap2
				end
			end
		end
	end

	local styleTag = isAdapted and ("Auto→" .. effStyle) or effStyle
	if picked.rank and picked.rank > 1 then
		out.best = picked.best
		out.ponder = picked.ponder
		out.evalCp = picked.evalCp
		out.mate = picked.mate
		out.pv = picked.pv
		out.san = nil
		out.ponderFrom = nil
		out.ponderTo = nil
		out = enrichMoveInfo(fen, out) or out
		out.gmRank = picked.rank
		out.gmLossCp = pickedGap
		out.engineLabel = string.format("%s · %s (PV%d -%dcp)", baseName, styleTag, picked.rank, pickedGap)
		out.engineKind = "gm"
	else
		out.gmRank = 1
		out.gmLossCp = 0
		out.engineLabel = string.format("%s · %s (PV1)", baseName, styleTag)
		out.engineKind = "gm"
	end
	return out
end

-- Speculative Ponder Prefetch: solve the position AFTER opponent's expected Stockfish reply during their turn!
-- Uses VPS speculative=1 (preemptible server-side), NEVER runs Cloud fallback, NEVER mutates FailStreaks.
local function launchPonderPrefetch(curFen, ponderUci, session)
	if not CONFIG.AntiEngineTurbo or not CONFIG.Enabled then
		return
	end
	if type(ponderUci) ~= "string" or #ponderUci < 4 then
		return
	end
	if CONFIG.EngineMode == "Luau" then
		return
	end
	if not hasVpsConfigured() or os.clock() < ClientCtx.VpsCooldownUntil then
		return
	end

	local b = PureChess.new(curFen)
	local pm = b:moveFromUci(ponderUci)
	if not pm then
		return
	end
	b:makeMove(pm)
	local nextFen = b:getFen()
	local f4 = fen4Key(nextFen)

	local turbo = CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive
	local suspect = CONFIG.AntiEngineTurbo and ClientCtx.Opp.suspect
	local prof = computeQueryProfile(session, turbo, suspect)
	local cKey = f4 .. "|" .. prof.cacheGroup

	if lookupSfCache(f4, prof.wantMultiPv, false) then
		return
	end
	if ClientCtx.PrefetchDone and not ClientCtx.PrefetchDone.done and ClientCtx.PrefetchFen4 == f4 and ClientCtx.PrefetchKey == cKey then
		return
	end

	ClientCtx.PrefetchGen += 1
	local myPGen = ClientCtx.PrefetchGen
	local pBox = { done = false, res = nil, fen4 = f4, cacheKey = cKey, gen = myPGen }
	ClientCtx.PrefetchKey = cKey
	ClientCtx.PrefetchFen4 = f4
	ClientCtx.PrefetchDone = pBox

	task.spawn(function()
		local cancelPrefetch = function()
			return (not ClientCtx.Alive) or (ClientCtx.PrefetchGen ~= myPGen)
		end
		local res = queryVpsStockfish(
			nextFen,
			prof.sfDepth,
			prof.vpsMoveTime,
			prof.wantMultiPv,
			math.min(prof.vpsTimeout, 1.8),
			cancelPrefetch,
			{ speculative = true, noPenalty = true }
		)
		if res and ClientCtx.Alive then
			res.engineLabel = (res.engineName or "Stockfish 19") .. " VPS (Ponder Hit)"
			res.engineKind = "vpssf"
			res.prefetched = true
			local actualGrp = deriveResultCacheGroup(res)
			cachePut(f4 .. "|" .. actualGrp, res)
			pBox.res = res
		end
		pBox.done = true
	end)
end

local function solvePosition(fen, session, gen, onStage)
	local function isCancelled()
		return (not ClientCtx.Alive) or (gen ~= ClientCtx.SearchGen)
	end
	local function reportStage(label, kind, stageTag)
		if isCancelled() then return end
		ClientCtx.ActiveEngine = label
		ClientCtx.ActiveEngineKind = kind or "thinking"
		if stageTag ~= nil then
			ClientCtx.ActiveStage = stageTag
		end
		if onStage then
			onStage(label, kind)
		end
	end

	-- Direct puzzle solution when available locally (non-live puzzles)
	if CONFIG.PuzzleHelper and session and (session.kind == "puzzle" or session.kind == "rush") then
		local pz = session.pz
		if pz and type(pz.sol) == "table" and type(pz.step) == "number" then
			local solUci = pz.sol[pz.step]
			if type(solUci) == "string" and #solUci >= 4 then
				local enriched = enrichMoveInfo(fen, {
					best = solUci,
					ponder = pz.sol[pz.step + 1],
					evalCp = (session.myColor or 1) * 500,
					mate = nil,
					depth = 99,
					ms = 0,
					pv = { solUci, pz.sol[pz.step + 1] },
					source = "Puzzle",
					engineLabel = "Puzzle Solution",
					engineKind = "puzzle",
				})
				if enriched then
					if not isCancelled() then
						ClientCtx.ActiveStage = nil
					end
					return enriched
				end
			end
		end
	end

	-- Auto-Farm Controlled-Loss Throw Phase routing (BlunderResign / PlayWeak / LateResign)
	if Farm.shouldUseThrowMove and Farm.shouldUseThrowMove(session) then
		reportStage("Farm · Blunder", "farm", "luau")
		local throwRes = Farm.pickThrowMove(fen, session, isCancelled)
		if throwRes and not isCancelled() then
			ClientCtx.ActiveStage = nil
			return throwRes
		end
	end

	local farmThrowSuppress = (CONFIG.AutoFarm and ClientCtx.Farm.throwArmed == true)
	local turbo = (not farmThrowSuppress) and CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and session and session.kind == "online"
	local suspect = (not farmThrowSuppress) and CONFIG.AntiEngineTurbo and ClientCtx.Opp.suspect and session and session.kind == "online"
	local prof = computeQueryProfile(session, turbo, suspect)
	local liveF4 = fen4Key(fen)

	local function finalizeCacheHit(sfHit, waitMs)
		local hitCopy = applyGmMoveShaper(fen, session, sfHit, turbo, suspect)
		hitCopy.ms = waitMs or 0
		if sfHit.prefetched then
			local baseLbl = hitCopy.engineLabel or ((sfHit.source == "VpsSF") and "Stockfish 19 VPS" or "Stockfish")
			if not string.find(baseLbl, "Ponder", 1, true) then
				hitCopy.engineLabel = baseLbl .. " · Ponder Hit"
			end
		else
			local baseLbl = hitCopy.engineLabel or "Stockfish"
			if not string.find(baseLbl, "Cached", 1, true) then
				hitCopy.engineLabel = baseLbl .. " (Cached)"
			end
		end
		if not isCancelled() then
			ClientCtx.ActiveStage = nil
		end
		return hitCopy
	end

	-- 1. Check Ponder/Stockfish cache BEFORE lowClockSwitch so 0ms SF19 ponder hits ALWAYS win under < 8s!
	if CONFIG.EngineMode ~= "Luau" then
		local sfHit = lookupSfCache(liveF4, prof.wantMultiPv, prof.lowClockSwitch)
		if sfHit then
			return finalizeCacheHit(sfHit, 0)
		end

		-- 2. If a matching speculative prefetch is already in-flight for this live fen4, await up to 0.65s (0.35s under <8s)
		local pBox = ClientCtx.PrefetchDone
		if pBox and not pBox.done and pBox.fen4 == liveF4 then
			local tAwait0 = os.clock()
			local awaitLimit = prof.lowClockSwitch and 0.35 or 0.65
			local awaitUntil = tAwait0 + awaitLimit
			reportStage("Stockfish 19 VPS (Ponder)", "thinking", "vps")
			while (not pBox.done) and (not isCancelled()) and os.clock() < awaitUntil do
				task.wait(0.02)
			end
			if isCancelled() then
				return nil
			end
			local awaitedHit = pBox.res or lookupSfCache(liveF4, prof.wantMultiPv, prof.lowClockSwitch)
			if awaitedHit then
				local actualMpv = tonumber(awaitedHit.multipv) or 1
				if prof.lowClockSwitch or prof.wantMultiPv <= 1 or actualMpv >= prof.wantMultiPv then
					return finalizeCacheHit(awaitedHit, math.floor((os.clock() - tAwait0) * 1000))
				end
			end
			-- v2.1.0 Fix #5: cancel timed-out or lower-MultiPV pBox before issuing live VPS call
			cancelPrefetchState()
		elseif pBox and not pBox.done and pBox.fen4 ~= liveF4 then
			-- Non-matching speculative prefetch: cancel client-side immediately so live request preempts cleanly
			cancelPrefetchState()
		end
	end

	-- 3. Apply lowClockSwitch (< 8s) only AFTER cache + active ponder check missed
	local mode = prof.lowClockSwitch and "Luau" or CONFIG.EngineMode
	if mode == "Luau" then
		local luauHit = ClientCtx.Cache[fenCacheKey(fen, "luau")]
		if luauHit then
			local hitCopy = table.clone(luauHit)
			hitCopy.ms = 0
			if not isCancelled() then
				ClientCtx.ActiveStage = nil
			end
			return hitCopy
		end
	end

	local function runLuau(tagLabel, tagKind)
		reportStage(tagLabel, "thinking", "luau")
		local recentUcis = (session and type(session.ucis) == "table") and session.ucis or nil
		local r = enrichMoveInfo(fen, PureChess.search(fen, CONFIG.LuauMaxDepth, prof.luauTime, isCancelled, recentUcis))
		if r then
			if r.source == "Book" then
				r.engineLabel = "Opening Book (Luau)"
				r.engineKind = "book"
			else
				r.engineLabel = tagLabel
				r.engineKind = tagKind
			end
		end
		return r
	end

	local res = nil
	if mode == "LocalWS" then
		reportStage("Local Stockfish WS", "thinking", "ws")
		res = queryLocalWs(fen, prof.sfDepth, isCancelled)
		if res then
			res.engineLabel = "Local Stockfish WS"
			res.engineKind = "localws"
		elseif not isCancelled() and prof.vpsReady then
			reportStage("Stockfish 19 VPS (WS Fallback)", "thinking", "vps")
			res = queryVpsStockfish(fen, prof.sfDepth, prof.vpsMoveTime, prof.wantMultiPv, prof.vpsTimeout, isCancelled)
			if res then
				res.engineLabel = (res.engineName or "Stockfish 19") .. " VPS (WS Fallback)"
				res.engineKind = "vpssf"
			end
		end
		if not res and not isCancelled() then
			reportStage("Stockfish Cloud (WS Fallback)", "thinking", "cloud")
			res = queryStockfishOnline(fen, math.min(prof.sfDepth, 15), prof.sfTimeout, isCancelled)
			if res then
				res.engineLabel = "Stockfish Cloud (WS Fallback)"
				res.engineKind = "stockfish"
			elseif not isCancelled() then
				res = runLuau("Offline Luau (Fallback)", "fallback")
			end
		end
	elseif mode == "Stockfish" or mode == "Hybrid" then
		local vpsAttempted = false
		if prof.vpsReady then
			vpsAttempted = true
			local styleLbl = prof.isAdapted and ("Auto→" .. prof.effStyle) or prof.effStyle
			local vpsTag = turbo and "Stockfish 19 VPS (Turbo)"
				or (prof.wantMultiPv > 1 and ("Stockfish 19 VPS · " .. styleLbl)
					or (prof.isAdapted and ("Stockfish 19 VPS · " .. styleLbl) or "Stockfish 19 VPS"))
			reportStage(vpsTag, "thinking", "vps")
			res = queryVpsStockfish(fen, prof.sfDepth, prof.vpsMoveTime, prof.wantMultiPv, prof.vpsTimeout, isCancelled)
			if res then
				local nm = res.engineName or "Stockfish 19"
				res.engineLabel = turbo and (nm .. " VPS (Turbo)") or (nm .. " VPS")
				res.engineKind = turbo and "turbo" or "vpssf"
			end
		end

		if not res and not isCancelled() then
			if os.clock() >= ClientCtx.SfCooldownUntil then
				local cloudTag = vpsAttempted and "Stockfish Cloud (VPS Fallback)" or (turbo and "Stockfish Turbo" or "Stockfish Cloud")
				reportStage(cloudTag, "thinking", "cloud")
				local cloudTimeout = vpsAttempted and prof.sfTimeout or prof.sfStandaloneTimeout
				res = queryStockfishOnline(fen, math.min(prof.sfDepth, 15), cloudTimeout, isCancelled)
				if res then
					res.engineLabel = cloudTag
					res.engineKind = turbo and "turbo" or "stockfish"
				end
			end
		end

		if not res and not isCancelled() then
			res = runLuau("Offline Luau (API Fallback)", "fallback")
		end
	else -- "Luau" (or Hybrid low-clock switch)
		res = runLuau(prof.lowClockSwitch and "Offline Luau (Low Clock)" or "Offline Luau", prof.lowClockSwitch and "fallback" or "luau")
	end

	if not isCancelled() then
		ClientCtx.ActiveStage = nil
		if res then
			-- v2.1.0 Fix #6a: never cache Book picks so Luau Opening Book stays varied across games
			if res.source ~= "Book" then
				local grp = deriveResultCacheGroup(res)
				cachePut(fenCacheKey(fen, grp), res)
			end
			res = applyGmMoveShaper(fen, session, res, turbo, suspect)
		end
	end
	return res
end

-- ============================================================================

-- 4. ISOLATED VISUAL OVERLAY (gethui() ScreenGui — ZERO TOUCH ON ChessUI)
-- ============================================================================
local uiParent = (type(gethui) == "function" and gethui()) or CoreGui

local overlayGui = Instance.new("ScreenGui")
overlayGui.Name = "RoChessOverlay_" .. tostring(math.random(10000, 99999))
overlayGui.ResetOnSpawn = false
overlayGui.IgnoreGuiInset = false -- Matches App.board.frame.AbsolutePosition 1:1
overlayGui.DisplayOrder = 100
overlayGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
overlayGui.Parent = uiParent

local boardProxy = Instance.new("Frame")
boardProxy.Name = "BoardProxy"
boardProxy.BackgroundTransparency = 1
boardProxy.ClipsDescendants = false
boardProxy.Visible = false
boardProxy.Parent = overlayGui

local hlLayer = Instance.new("Frame")
hlLayer.Name = "Highlights"
hlLayer.BackgroundTransparency = 1
hlLayer.Size = UDim2.fromScale(1, 1)
hlLayer.ZIndex = 1
hlLayer.Parent = boardProxy

local arrowLayer = Instance.new("Frame")
arrowLayer.Name = "Arrows"
arrowLayer.BackgroundTransparency = 1
arrowLayer.Size = UDim2.fromScale(1, 1)
arrowLayer.ZIndex = 2
arrowLayer.Parent = boardProxy

local badgeLayer = Instance.new("Frame")
badgeLayer.Name = "Badges"
badgeLayer.BackgroundTransparency = 1
badgeLayer.Size = UDim2.fromScale(1, 1)
badgeLayer.ZIndex = 3
badgeLayer.Parent = boardProxy

-- Procedural anti-aliased triangular arrowhead (4x4 supersampled EditableImage)
local arrowHeadContent = nil
local arrowHeadImageObj = nil
do
	local ok, contentObj, imgObj = pcall(function()
		local buf = buffer.create(65536) -- 128 x 128 x 4 RGBA
		for y = 0, 127 do
			for x = 0, 127 do
				local hits = 0
				for sy = 0, 3 do
					local py = y + (sy + 0.5) / 4
					for sx = 0, 3 do
						local px = x + (sx + 0.5) / 4
						-- Triangle pointing right (+X): tip at (128, 64), base at x=0, y in [0..128]
						if math.abs(py - 64) <= (1 - px / 128) * 64 then
							hits += 1
						end
					end
				end
				local alpha = math.floor(hits / 16 * 255 + 0.5)
				local off = (y * 128 + x) * 4
				buffer.writeu32(buf, off, alpha * 16777216 + 16777215) -- White RGB + alpha
			end
		end
		local ei = AssetService:CreateEditableImage({ Size = Vector2.new(128, 128) })
		ei:WritePixelsBuffer(Vector2.zero, Vector2.new(128, 128), buf)
		return Content.fromObject(ei), ei
	end)
	if ok and contentObj then
		arrowHeadContent = contentObj
		arrowHeadImageObj = imgObj
	end
end

-- Square Highlights (From & To) — clean subtle tint
local function makeHighlight(name, color)
	local f = Instance.new("Frame")
	f.Name = name
	f.Size = UDim2.fromScale(0.125, 0.125)
	f.BackgroundColor3 = color
	f.BackgroundTransparency = 0.78
	f.BorderSizePixel = 0
	f.Visible = false
	f.Parent = hlLayer
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0.06, 0)
	c.Parent = f
	local st = Instance.new("UIStroke")
	st.Color = color
	st.Thickness = 1.8
	st.Transparency = 0.25
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = f
	return f, st
end

local hlFromFrame, hlFromStroke = makeHighlight("FromHL", Color3.fromRGB(56, 217, 169))
local hlToFrame, hlToStroke = makeHighlight("ToHL", Color3.fromRGB(56, 217, 169))

-- Promotion Badge
local promoBadge = Instance.new("TextLabel")
promoBadge.Name = "PromoBadge"
promoBadge.Size = UDim2.fromOffset(30, 22)
promoBadge.AnchorPoint = Vector2.new(1, 0)
promoBadge.BackgroundColor3 = Color3.fromRGB(240, 198, 74)
promoBadge.TextColor3 = Color3.fromRGB(18, 20, 26)
promoBadge.Font = Enum.Font.GothamBold
promoBadge.TextSize = 13
promoBadge.Text = "=Q"
promoBadge.Visible = false
promoBadge.Parent = badgeLayer
do
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = promoBadge
	local st = Instance.new("UIStroke")
	st.Color = Color3.fromRGB(18, 20, 26)
	st.Thickness = 1.5
	st.Parent = promoBadge
end

-- Mode / Engine Color Palette (shared by Board Arrows, Highlights, and Draggable Tactical HUD)
local BADGE_COLORS = {
	vpssf = Color3.fromRGB(52, 211, 255),
	gm = Color3.fromRGB(72, 224, 168),
	farm = Color3.fromRGB(245, 138, 86),
	stockfish = Color3.fromRGB(56, 217, 169),
	turbo = Color3.fromRGB(240, 86, 86),
	suspect = Color3.fromRGB(255, 154, 74),
	localws = Color3.fromRGB(96, 185, 255),
	luau = Color3.fromRGB(168, 130, 255),
	fallback = Color3.fromRGB(235, 168, 76),
	book = Color3.fromRGB(120, 210, 150),
	puzzle = Color3.fromRGB(245, 196, 81),
	mate = Color3.fromRGB(245, 196, 81),
	thinking = Color3.fromRGB(245, 196, 81),
	idle = Color3.fromRGB(110, 118, 138),
}

-- RoChess-Native Draggable Coach HUD (studio-illustrated vector Coach avatars, clean BuilderSans typography)
local HUD = {
	root = nil,
	card = nil,
	stroke = nil,
	dot = nil,
	title = nil,
	evalPill = nil,
	evalStroke = nil,
	evalText = nil,
	fyiText = nil,
	grip = nil,
	avatarFrame = nil,
	avatarImg = nil,
	avatarRing = nil,
	avatarAssets = {},
	-- Runtime ClientCtx
	dragging = false,
	customPos = false,
	tempHiddenForClick = false,
	lastClickAt = 0,
	lastKind = "idle",
	lastMood = "",
	lastMsg = "",
	bounceStartAt = 0,
	hovered = false,
}

local COACH_ASSET_BASE = "https://raw.githubusercontent.com/bevankeren/rochess/main/assets/coach/"
local COACH_MOODS = { "calm", "hyped", "smug", "cool", "panic", "thinking", "draw", "mischief", "sleepy" }
local COACH_FALLBACK_THUMB = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", LocalPlayer.UserId)

local function preloadCoachAvatars()
	local getAssetFn = (type(getcustomasset) == "function" and getcustomasset)
		or (type(getsynasset) == "function" and getsynasset)
		or nil
	if not getAssetFn or type(writefile) ~= "function" or type(isfile) ~= "function" then
		return
	end
	if type(isfolder) == "function" and type(makefolder) == "function" then
		pcall(function()
			if not isfolder("BeverlyHub") then makefolder("BeverlyHub") end
			if not isfolder("BeverlyHub/RoChess") then makefolder("BeverlyHub/RoChess") end
			if not isfolder("BeverlyHub/RoChess/coach_v1") then makefolder("BeverlyHub/RoChess/coach_v1") end
		end)
	end
	local function fetchBytes(url)
		local ok, body = pcall(function() return game:HttpGet(url) end)
		if ok and type(body) == "string" and #body > 200 and string.sub(body, 1, 4) == "\137PNG" then
			return body
		end
		if type(httpRequest) == "function" then
			local rok, rres = pcall(httpRequest, { Url = url, Method = "GET" })
			if rok and type(rres) == "table" and rres.Success and type(rres.Body) == "string"
				and #rres.Body > 200 and string.sub(rres.Body, 1, 4) == "\137PNG"
			then
				return rres.Body
			end
		end
		return nil
	end
	task.spawn(function()
		for _, mood in ipairs(COACH_MOODS) do
			if not ClientCtx.Alive then
				return
			end
			local path = "BeverlyHub/RoChess/coach_v1/" .. mood .. ".png"
			local ready = false
			local okExist, exists = pcall(isfile, path)
			if okExist and exists then
				ready = true
			else
				local png = fetchBytes(COACH_ASSET_BASE .. mood .. ".png")
				if png then
					local okW = pcall(writefile, path, png)
					ready = okW == true
				end
			end
			if ready then
				local okId, assetId = pcall(getAssetFn, path)
				if okId and type(assetId) == "string" and assetId ~= "" then
					HUD.avatarAssets[mood] = assetId
					if HUD.avatarImg and (HUD.lastMood == mood or (HUD.lastMood == "" and mood == "calm")) then
						HUD.avatarImg.Image = assetId
					end
				end
			end
		end
	end)
end

local function applyCoachMood(mood)
	mood = mood or "calm"
	if HUD.lastMood == mood or not HUD.avatarImg then
		return
	end
	HUD.lastMood = mood
	local imgId = HUD.avatarAssets[mood] or HUD.avatarAssets.calm or COACH_FALLBACK_THUMB
	if HUD.avatarImg.Image ~= imgId then
		HUD.avatarImg.Image = imgId
	end
end

function HUD.say(msg, mood, accentCol)
	if not HUD.fyiText then
		return
	end
	applyCoachMood(mood)
	if HUD.avatarRing then
		local ringCol = Color3.fromRGB(72, 76, 86)
		if mood == "hyped" then
			ringCol = Color3.fromRGB(242, 190, 66)
		elseif mood == "panic" or mood == "cool" then
			ringCol = Color3.fromRGB(214, 72, 68)
		elseif mood == "smug" then
			ringCol = Color3.fromRGB(46, 196, 182)
		elseif mood == "mischief" then
			ringCol = Color3.fromRGB(245, 166, 65)
		elseif accentCol then
			ringCol = Color3.fromRGB(72, 76, 86):Lerp(accentCol, 0.45)
		end
		HUD.avatarRing.Color = ringCol
	end
	if HUD.lastMsg ~= msg then
		HUD.lastMsg = msg
		HUD.fyiText.Text = msg
		HUD.bounceStartAt = os.clock()
	end
end

function HUD.tickAnim(now)
	-- Subtle crisp pop-bounce on avatar when Coach drops a new line
	if HUD.avatarFrame then
		local dt = now - (HUD.bounceStartAt or 0)
		local yOff = 10
		if dt >= 0 and dt < 0.22 then
			yOff = 10 - math.floor(math.sin((dt / 0.22) * math.pi) * 2.6 + 0.5)
		end
		if HUD.avatarFrame.Position.Y.Offset ~= yOff then
			HUD.avatarFrame.Position = UDim2.fromOffset(12, yOff)
		end
	end
	-- Gentle dot pulse only while actively thinking or Turbo
	if HUD.dot then
		if HUD.lastKind == "thinking" or HUD.lastKind == "turbo" then
			HUD.dot.BackgroundTransparency = 0.08 + 0.38 * (0.5 + 0.5 * math.sin(now * 6.0))
		else
			HUD.dot.BackgroundTransparency = (HUD.lastKind == "idle") and 0.35 or 0.06
		end
	end
end

do
	-- Transparent outer wrapper keeps card + soft drop-shadow locked together while dragging
	local wrap = Instance.new("Frame")
	wrap.Name = "TacticalHudCard"
	wrap.AnchorPoint = Vector2.new(0.5, 0)
	wrap.Position = UDim2.new(0.5, 0, 0, 10)
	wrap.Size = UDim2.fromOffset(436, 78)
	wrap.BackgroundTransparency = 1
	wrap.BorderSizePixel = 0
	wrap.Active = true
	wrap.ZIndex = 12
	wrap.Visible = false
	wrap.Parent = overlayGui
	HUD.root = wrap

	local shadow = Instance.new("Frame")
	shadow.Name = "DropShadow"
	shadow.Position = UDim2.fromOffset(0, 3)
	shadow.Size = UDim2.new(1, 0, 1, -2)
	shadow.BackgroundColor3 = Color3.fromRGB(10, 11, 14)
	shadow.BackgroundTransparency = 0.52
	shadow.BorderSizePixel = 0
	shadow.ZIndex = 11
	shadow.Parent = wrap
	local shCorner = Instance.new("UICorner")
	shCorner.CornerRadius = UDim.new(0, 14)
	shCorner.Parent = shadow

	-- Main RoChess-native matte panel (Theme.panelHeader = 36,38,42; Theme.outline = 64,68,76)
	local card = Instance.new("Frame")
	card.Name = "CoachCard"
	card.Position = UDim2.fromOffset(0, 0)
	card.Size = UDim2.new(1, 0, 1, -2)
	card.BackgroundColor3 = Color3.fromRGB(36, 38, 42)
	card.BackgroundTransparency = 0.02
	card.BorderSizePixel = 0
	card.ClipsDescendants = true
	card.ZIndex = 12
	card.Parent = wrap
	HUD.card = card

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 14)
	corner.Parent = card

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(64, 68, 76)
	stroke.Thickness = 1.1
	stroke.Transparency = 0.08
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = card
	HUD.stroke = stroke

	-- Circular Studio-Illustrated Coach Portrait (56x56)
	local avFrame = Instance.new("Frame")
	avFrame.Name = "CoachPortrait"
	avFrame.Position = UDim2.fromOffset(12, 10)
	avFrame.Size = UDim2.fromOffset(56, 56)
	avFrame.BackgroundColor3 = Color3.fromRGB(48, 52, 62)
	avFrame.BorderSizePixel = 0
	avFrame.ClipsDescendants = true
	avFrame.ZIndex = 13
	avFrame.Parent = card
	HUD.avatarFrame = avFrame

	local avCorner = Instance.new("UICorner")
	avCorner.CornerRadius = UDim.new(1, 0)
	avCorner.Parent = avFrame

	local avRing = Instance.new("UIStroke")
	avRing.Color = Color3.fromRGB(72, 76, 86)
	avRing.Thickness = 1.6
	avRing.Transparency = 0.08
	avRing.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	avRing.Parent = avFrame
	HUD.avatarRing = avRing

	local avImg = Instance.new("ImageLabel")
	avImg.Name = "AvatarImg"
	avImg.BackgroundTransparency = 1
	avImg.Size = UDim2.fromScale(1, 1)
	avImg.ScaleType = Enum.ScaleType.Crop
	avImg.Image = COACH_FALLBACK_THUMB
	avImg.ZIndex = 14
	avImg.Parent = avFrame
	local imgCorner = Instance.new("UICorner")
	imgCorner.CornerRadius = UDim.new(1, 0)
	imgCorner.Parent = avImg
	HUD.avatarImg = avImg

	-- Top Meta Row: Status Dot + Crisp Engine Context + High-Contrast Eval Pill + Drag Grip
	local dot = Instance.new("Frame")
	dot.Name = "PulseDot"
	dot.AnchorPoint = Vector2.new(0.5, 0.5)
	dot.Position = UDim2.fromOffset(82, 18)
	dot.Size = UDim2.fromOffset(7, 7)
	dot.BackgroundColor3 = Color3.fromRGB(74, 127, 214)
	dot.BorderSizePixel = 0
	dot.ZIndex = 13
	dot.Parent = card
	local dotCorner = Instance.new("UICorner")
	dotCorner.CornerRadius = UDim.new(1, 0)
	dotCorner.Parent = dot
	HUD.dot = dot

	local title = Instance.new("TextLabel")
	title.Name = "EngineTitle"
	title.BackgroundTransparency = 1
	title.Position = UDim2.fromOffset(92, 9)
	title.Size = UDim2.new(1, -182, 0, 18)
	title.FontFace = Font.fromEnum(Enum.Font.BuilderSansMedium)
	title.TextSize = 12
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextTruncate = Enum.TextTruncate.AtEnd
	title.TextColor3 = Color3.fromRGB(178, 182, 190)
	title.Text = "Stockfish 19 · Ready"
	title.ZIndex = 13
	title.Parent = card
	HUD.title = title

	-- High-contrast Chess.com/Lichess Eval Pill
	local evalPill = Instance.new("Frame")
	evalPill.Name = "EvalPill"
	evalPill.AnchorPoint = Vector2.new(1, 0)
	evalPill.Position = UDim2.new(1, -28, 0, 8)
	evalPill.Size = UDim2.fromOffset(58, 20)
	evalPill.BackgroundColor3 = Color3.fromRGB(50, 52, 57)
	evalPill.BorderSizePixel = 0
	evalPill.ZIndex = 13
	evalPill.Parent = card
	local epCorner = Instance.new("UICorner")
	epCorner.CornerRadius = UDim.new(0, 6)
	epCorner.Parent = evalPill
	local epStroke = Instance.new("UIStroke")
	epStroke.Color = Color3.fromRGB(74, 78, 88)
	epStroke.Thickness = 1
	epStroke.Transparency = 0.35
	epStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	epStroke.Parent = evalPill
	HUD.evalPill = evalPill
	HUD.evalStroke = epStroke

	local evalText = Instance.new("TextLabel")
	evalText.Name = "EvalText"
	evalText.BackgroundTransparency = 1
	evalText.Size = UDim2.fromScale(1, 1)
	evalText.FontFace = Font.new(Font.fromEnum(Enum.Font.RobotoMono).Family, Enum.FontWeight.Bold)
	evalText.TextSize = 12
	evalText.TextColor3 = Color3.fromRGB(243, 244, 246)
	evalText.Text = "0.0"
	evalText.ZIndex = 14
	evalText.Parent = evalPill
	HUD.evalText = evalText

	local grip = Instance.new("TextLabel")
	grip.Name = "Grip"
	grip.BackgroundTransparency = 1
	grip.AnchorPoint = Vector2.new(1, 0)
	grip.Position = UDim2.new(1, -9, 0, 8)
	grip.Size = UDim2.fromOffset(14, 19)
	grip.FontFace = Font.fromEnum(Enum.Font.BuilderSansBold)
	grip.TextSize = 13
	grip.TextColor3 = Color3.fromRGB(108, 114, 126)
	grip.Text = "⋮⋮"
	grip.ZIndex = 13
	grip.Parent = card
	HUD.grip = grip

	-- Main Coach Dialogue (BuilderSans 14px, generous right padding — never clips!)
	local fyiText = Instance.new("TextLabel")
	fyiText.Name = "CoachSpeech"
	fyiText.BackgroundTransparency = 1
	fyiText.Position = UDim2.fromOffset(79, 31)
	fyiText.Size = UDim2.new(1, -95, 0, 38)
	fyiText.FontFace = Font.fromEnum(Enum.Font.BuilderSansMedium)
	fyiText.TextSize = 14
	fyiText.LineHeight = 1.14
	fyiText.TextWrapped = true
	fyiText.TextXAlignment = Enum.TextXAlignment.Left
	fyiText.TextYAlignment = Enum.TextYAlignment.Top
	fyiText.TextColor3 = Color3.fromRGB(243, 244, 246)
	fyiText.Text = "Siap nemenin main. Kartu ini bisa di-drag (double-click reset)."
	fyiText.ZIndex = 13
	fyiText.Parent = card
	HUD.fyiText = fyiText

	applyCoachMood("calm")
	preloadCoachAvatars()

	-- Subtle hover feedback on grip
	trackConn(wrap.MouseEnter:Connect(function()
		HUD.hovered = true
		if HUD.grip then HUD.grip.TextColor3 = Color3.fromRGB(196, 202, 214) end
	end))
	trackConn(wrap.MouseLeave:Connect(function()
		HUD.hovered = false
		if HUD.grip then HUD.grip.TextColor3 = Color3.fromRGB(108, 114, 126) end
	end))

	-- Smooth drag + double-click reset (clamped inside screen bounds)
	local dragStartMouse = nil
	local dragStartPos = nil
	local movedDuringDrag = false

	trackConn(wrap.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			local now = os.clock()
			if (now - HUD.lastClickAt) <= 0.32 and not movedDuringDrag then
				HUD.customPos = false
				wrap.AnchorPoint = Vector2.new(0.5, 0)
				wrap.Position = UDim2.new(0.5, 0, 0, 10)
				HUD.lastClickAt = 0
				return
			end
			HUD.lastClickAt = now
			HUD.dragging = true
			movedDuringDrag = false
			dragStartMouse = Vector2.new(input.Position.X, input.Position.Y)
			local absPos = wrap.AbsolutePosition
			wrap.AnchorPoint = Vector2.new(0, 0)
			wrap.Position = UDim2.fromOffset(absPos.X, absPos.Y)
			dragStartPos = absPos
		end
	end))

	trackConn(UserInputService.InputChanged:Connect(function(input)
		if not HUD.dragging or not dragStartMouse or not dragStartPos then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			local delta = Vector2.new(input.Position.X, input.Position.Y) - dragStartMouse
			if delta.Magnitude >= 4 then
				movedDuringDrag = true
				HUD.customPos = true
			end
			local cam = workspace.CurrentCamera
			local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
			local inset = GuiService:GetGuiInset()
			local maxX = math.max(8, vp.X - wrap.AbsoluteSize.X - 8)
			local maxY = math.max(8, vp.Y - inset.Y - wrap.AbsoluteSize.Y - 8)
			local nx = math.clamp(dragStartPos.X + delta.X, 8, maxX)
			local ny = math.clamp(dragStartPos.Y + delta.Y, 6, maxY)
			wrap.Position = UDim2.fromOffset(nx, ny)
		end
	end))

	trackConn(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			HUD.dragging = false
		end
	end))
end

-- Broadcast-Grade Vertical Eval & Win-Chance Bar docked left of board (RoChess-native + viewport-clamped)
local EVALBAR = {
	frame = nil,
	whiteFill = nil,
	horizon = nil,
	scoreLabel = nil,
	winPctLabel = nil,
	oppPctLabel = nil,
	tooltip = nil,
	tipTop = nil,
	tipSub = nil,
	hovered = false,
	lastAtBottom = true,
	lastVisTop = 0,
	lastVisBot = 600,
}
do
	local bar = Instance.new("Frame")
	bar.Name = "EvalBar"
	bar.BackgroundColor3 = Color3.fromRGB(36, 38, 42)
	bar.BorderSizePixel = 0
	bar.ClipsDescendants = true
	bar.Visible = false
	bar.ZIndex = 6
	bar.Parent = overlayGui
	EVALBAR.frame = bar

	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = bar
	local st = Instance.new("UIStroke")
	st.Color = Color3.fromRGB(64, 68, 76)
	st.Thickness = 1
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = bar

	local wf = Instance.new("Frame")
	wf.Name = "WhiteFill"
	wf.BackgroundColor3 = Color3.fromRGB(240, 239, 234)
	wf.BorderSizePixel = 0
	wf.AnchorPoint = Vector2.new(0, 1)
	wf.Position = UDim2.fromScale(0, 1)
	wf.Size = UDim2.fromScale(1, 0.5)
	wf.ZIndex = 7
	wf.Parent = bar
	EVALBAR.whiteFill = wf

	-- Crisp 2px advantage horizon line tracking White/Black balance
	local horizon = Instance.new("Frame")
	horizon.Name = "Horizon"
	horizon.AnchorPoint = Vector2.new(0, 0.5)
	horizon.Position = UDim2.fromScale(0, 0.5)
	horizon.Size = UDim2.new(1, 0, 0, 2)
	horizon.BackgroundColor3 = Color3.fromRGB(118, 124, 138)
	horizon.BorderSizePixel = 0
	horizon.ZIndex = 9
	horizon.Parent = bar
	EVALBAR.horizon = horizon

	-- Subtle 50% equilibrium notch (left + right)
	for _, xSpec in ipairs({ { 0, 0 }, { 1, 1 } }) do
		local tk = Instance.new("Frame")
		tk.AnchorPoint = Vector2.new(xSpec[1], 0.5)
		tk.Position = UDim2.fromScale(xSpec[2], 0.50)
		tk.Size = UDim2.fromOffset(5, 1)
		tk.BackgroundColor3 = Color3.fromRGB(130, 136, 150)
		tk.BackgroundTransparency = 0.25
		tk.BorderSizePixel = 0
		tk.ZIndex = 8
		tk.Parent = bar
	end

	-- Winning-side primary Eval Score (viewport-clamped so never clipped off-screen!)
	local scoreLbl = Instance.new("TextLabel")
	scoreLbl.Name = "EvalScore"
	scoreLbl.BackgroundTransparency = 1
	scoreLbl.Size = UDim2.new(1, 0, 0, 15)
	scoreLbl.AnchorPoint = Vector2.new(0, 1)
	scoreLbl.Position = UDim2.new(0, 0, 1, -4)
	scoreLbl.FontFace = Font.fromEnum(Enum.Font.BuilderSansBold)
	scoreLbl.TextSize = 11
	scoreLbl.TextColor3 = Color3.fromRGB(24, 26, 32)
	scoreLbl.Text = "0.0"
	scoreLbl.ZIndex = 10
	scoreLbl.Parent = bar
	EVALBAR.scoreLabel = scoreLbl

	-- Winning-side secondary Win-Chance %
	local pctLbl = Instance.new("TextLabel")
	pctLbl.Name = "WinPct"
	pctLbl.BackgroundTransparency = 1
	pctLbl.Size = UDim2.new(1, 0, 0, 12)
	pctLbl.AnchorPoint = Vector2.new(0, 1)
	pctLbl.Position = UDim2.new(0, 0, 1, -18)
	pctLbl.FontFace = Font.new(Font.fromEnum(Enum.Font.RobotoMono).Family, Enum.FontWeight.Bold)
	pctLbl.TextSize = 9
	pctLbl.TextColor3 = Color3.fromRGB(82, 86, 98)
	pctLbl.Text = "50%"
	pctLbl.ZIndex = 10
	pctLbl.Parent = bar
	EVALBAR.winPctLabel = pctLbl

	-- Opposite-end subtle remaining Win % (hidden when trailing region <20%)
	local oppLbl = Instance.new("TextLabel")
	oppLbl.Name = "OppPct"
	oppLbl.BackgroundTransparency = 1
	oppLbl.Size = UDim2.new(1, 0, 0, 12)
	oppLbl.AnchorPoint = Vector2.new(0, 0)
	oppLbl.Position = UDim2.new(0, 0, 0, 4)
	oppLbl.FontFace = Font.new(Font.fromEnum(Enum.Font.RobotoMono).Family, Enum.FontWeight.Medium)
	oppLbl.TextSize = 9
	oppLbl.TextColor3 = Color3.fromRGB(168, 174, 186)
	oppLbl.Text = "50%"
	oppLbl.ZIndex = 10
	oppLbl.Parent = bar
	EVALBAR.oppPctLabel = oppLbl

	-- RoChess-native Hover Breakdown Card
	local tip = Instance.new("Frame")
	tip.Name = "EvalTooltip"
	tip.Size = UDim2.fromOffset(182, 42)
	tip.BackgroundColor3 = Color3.fromRGB(36, 38, 42)
	tip.BackgroundTransparency = 0.02
	tip.BorderSizePixel = 0
	tip.Visible = false
	tip.ZIndex = 16
	tip.Parent = overlayGui
	local tc = Instance.new("UICorner")
	tc.CornerRadius = UDim.new(0, 10)
	tc.Parent = tip
	local tst = Instance.new("UIStroke")
	tst.Color = Color3.fromRGB(64, 68, 76)
	tst.Thickness = 1
	tst.Parent = tip
	EVALBAR.tooltip = tip

	local tipTop = Instance.new("TextLabel")
	tipTop.BackgroundTransparency = 1
	tipTop.Position = UDim2.fromOffset(10, 5)
	tipTop.Size = UDim2.new(1, -20, 0, 16)
	tipTop.FontFace = Font.fromEnum(Enum.Font.BuilderSansBold)
	tipTop.TextSize = 12
	tipTop.TextXAlignment = Enum.TextXAlignment.Left
	tipTop.TextColor3 = Color3.fromRGB(243, 244, 246)
	tipTop.Text = "Putih 50%  ·  Hitam 50%"
	tipTop.ZIndex = 17
	tipTop.Parent = tip
	EVALBAR.tipTop = tipTop

	local tipSub = Instance.new("TextLabel")
	tipSub.BackgroundTransparency = 1
	tipSub.Position = UDim2.fromOffset(10, 22)
	tipSub.Size = UDim2.new(1, -20, 0, 14)
	tipSub.FontFace = Font.fromEnum(Enum.Font.BuilderSansMedium)
	tipSub.TextSize = 11
	tipSub.TextXAlignment = Enum.TextXAlignment.Left
	tipSub.TextColor3 = Color3.fromRGB(178, 182, 190)
	tipSub.Text = "Eval 0.00 · Seimbang"
	tipSub.ZIndex = 17
	tipSub.Parent = tip
	EVALBAR.tipSub = tipSub

	trackConn(bar.MouseEnter:Connect(function()
		EVALBAR.hovered = true
		if bar.Visible then
			tip.Visible = true
		end
	end))
	trackConn(bar.MouseLeave:Connect(function()
		EVALBAR.hovered = false
		tip.Visible = false
	end))
end

local function sqColRow(sq64, flipped)
	local f = (sq64 - 1) % 8
	local r = (sq64 - 1) // 8
	if flipped then
		return 7 - f, r
	end
	return f, 7 - r
end

local function sqCenterLocal(sq64, flipped, sqPx)
	local c, r = sqColRow(sq64, flipped)
	return Vector2.new((c + 0.5) * sqPx, (r + 0.5) * sqPx)
end

-- Unified CanvasGroup Arrow Drawer (supports straight + L-shaped knight arrows, zero overlap seams)
local activeArrows = {}

local function clearArrows()
	for _, g in ipairs(activeArrows) do
		if g and g.Parent then
			g:Destroy()
		end
	end
	table.clear(activeArrows)
	ClientCtx.LastArrowSig = ""
end

local function drawBoardArrow(fromSq, toSq, flipped, sqPx, color, transparency, zOrder)
	if not fromSq or not toSq or fromSq == toSq or sqPx <= 4 then
		return
	end
	local p1 = sqCenterLocal(fromSq, flipped, sqPx)
	local p2 = sqCenterLocal(toSq, flipped, sqPx)
	local delta = p2 - p1
	if delta.Magnitude < 2 then return end

	local cg = Instance.new("CanvasGroup")
	cg.Name = "ChessArrow"
	cg.BackgroundTransparency = 1
	cg.Size = UDim2.fromScale(1, 1)
	cg.GroupTransparency = transparency or 0.18
	cg.ZIndex = zOrder or 2
	cg.Parent = arrowLayer
	table.insert(activeArrows, cg)

	local shaftW = math.max(5, math.floor(sqPx * 0.16))
	local headL = math.max(12, math.floor(sqPx * 0.36))
	local headW = math.max(16, math.floor(sqPx * 0.48))
	local tailInset = sqPx * 0.20
	local tipInset = sqPx * 0.08

	local dx = math.abs(math.floor(delta.X / sqPx + 0.5))
	local dy = math.abs(math.floor(delta.Y / sqPx + 0.5))
	local isKnight = (dx == 1 and dy == 2) or (dx == 2 and dy == 1)

	local function addCircle(pt, diam)
		local cFrame = Instance.new("Frame")
		cFrame.BorderSizePixel = 0
		cFrame.BackgroundColor3 = color
		cFrame.AnchorPoint = Vector2.new(0.5, 0.5)
		cFrame.Position = UDim2.fromOffset(pt.X, pt.Y)
		cFrame.Size = UDim2.fromOffset(diam, diam)
		cFrame.Parent = cg
		local uc = Instance.new("UICorner")
		uc.CornerRadius = UDim.new(0.5, 0)
		uc.Parent = cFrame
	end

	local function addBar(a, b)
		local seg = b - a
		local len = seg.Magnitude
		if len < 1 then return end
		local mid = (a + b) / 2
		local f = Instance.new("Frame")
		f.BorderSizePixel = 0
		f.BackgroundColor3 = color
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.Position = UDim2.fromOffset(mid.X, mid.Y)
		f.Size = UDim2.fromOffset(len, shaftW)
		f.Rotation = math.deg(math.atan2(seg.Y, seg.X))
		f.Parent = cg
	end

	local tipDir, shaftStart, tipPos
	if isKnight then
		-- L-shape: longer leg first, rounded tail + exact 90-degree rounded elbow
		local bend = (dx > dy) and Vector2.new(p2.X, p1.Y) or Vector2.new(p1.X, p2.Y)
		local leg1Dir = (bend - p1).Unit
		local start1 = p1 + leg1Dir * tailInset
		addCircle(start1, shaftW)
		addBar(start1, bend)
		addCircle(bend, shaftW)

		tipDir = (p2 - bend).Unit
		shaftStart = bend
		tipPos = p2 - tipDir * tipInset
	else
		tipDir = delta.Unit
		shaftStart = p1 + tipDir * tailInset
		tipPos = p2 - tipDir * tipInset
		addCircle(shaftStart, shaftW)
	end

	local shaftEnd = tipPos - tipDir * (headL - 2)
	if (shaftEnd - shaftStart):Dot(tipDir) > 1 then
		addBar(shaftStart, shaftEnd)
	end

	local headCenter = tipPos - tipDir * (headL * 0.5)
	local angleDeg = math.deg(math.atan2(tipDir.Y, tipDir.X))

	if arrowHeadContent then
		local head = Instance.new("ImageLabel")
		head.Name = "Head"
		head.BackgroundTransparency = 1
		head.ImageContent = arrowHeadContent
		head.ImageColor3 = color
		head.ScaleType = Enum.ScaleType.Stretch
		head.AnchorPoint = Vector2.new(0.5, 0.5)
		head.Position = UDim2.fromOffset(headCenter.X, headCenter.Y)
		head.Size = UDim2.fromOffset(headL, headW)
		head.Rotation = angleDeg
		head.Parent = cg
	else
		-- Crisp fallback chevron
		for _, sgn in { -1, 1 } do
			local wing = Instance.new("Frame")
			wing.BorderSizePixel = 0
			wing.BackgroundColor3 = color
			wing.AnchorPoint = Vector2.new(1, 0.5)
			wing.Position = UDim2.fromOffset(tipPos.X, tipPos.Y)
			wing.Size = UDim2.fromOffset(headL * 0.95, shaftW * 0.85)
			wing.Rotation = angleDeg + sgn * 36
			wing.Parent = cg
			local wc = Instance.new("UICorner")
			wc.CornerRadius = UDim.new(0.5, 0)
			wc.Parent = wing
		end
	end
end

local function formatEvalText(cp, mate)
	if mate and mate ~= 0 then
		return (mate > 0 and "+M" or "-M") .. tostring(math.abs(mate))
	end
	local pawns = (cp or 0) / 100
	if pawns > 0 then
		return string.format("+%.2f", pawns)
	elseif pawns < 0 then
		return string.format("%.2f", pawns)
	end
	return "0.00"
end

local function positionEvalBarLabels(atBottom, visTop, visBot)
	if not EVALBAR.scoreLabel then
		return
	end
	local topY = math.max(4, math.floor((visTop or 0) + 4))
	local botY = math.max(topY + 34, math.floor((visBot or 400) - 4))
	if atBottom then
		EVALBAR.scoreLabel.AnchorPoint = Vector2.new(0, 1)
		EVALBAR.scoreLabel.Position = UDim2.fromOffset(0, botY)
		EVALBAR.winPctLabel.AnchorPoint = Vector2.new(0, 1)
		EVALBAR.winPctLabel.Position = UDim2.fromOffset(0, botY - 14)
		EVALBAR.oppPctLabel.AnchorPoint = Vector2.new(0, 0)
		EVALBAR.oppPctLabel.Position = UDim2.fromOffset(0, topY)
	else
		EVALBAR.scoreLabel.AnchorPoint = Vector2.new(0, 0)
		EVALBAR.scoreLabel.Position = UDim2.fromOffset(0, topY)
		EVALBAR.winPctLabel.AnchorPoint = Vector2.new(0, 0)
		EVALBAR.winPctLabel.Position = UDim2.fromOffset(0, topY + 14)
		EVALBAR.oppPctLabel.AnchorPoint = Vector2.new(0, 1)
		EVALBAR.oppPctLabel.Position = UDim2.fromOffset(0, botY)
	end
end

local function updateEvalBarVisual(cp, mate, flipped)
	if not EVALBAR.frame then
		return
	end
	local isMate = (mate ~= nil and mate ~= 0)
	local whiteWinPct, whiteFrac
	if isMate then
		whiteWinPct = (mate > 0) and 100 or 0
		whiteFrac = (mate > 0) and 0.975 or 0.025
	else
		-- Official Lichess / Stockfish logistic winning-chance curve
		local clamped = math.clamp(cp or 0, -1500, 1500)
		whiteWinPct = 100 / (1 + math.exp(-0.00368208 * clamped))
		whiteFrac = math.clamp(whiteWinPct / 100, 0.035, 0.965)
	end

	local ti = TweenInfo.new(0.28, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
	EVALBAR.whiteFill.AnchorPoint = flipped and Vector2.new(0, 0) or Vector2.new(0, 1)
	EVALBAR.whiteFill.Position = flipped and UDim2.fromScale(0, 0) or UDim2.fromScale(0, 1)
	TweenService:Create(EVALBAR.whiteFill, ti, {
		Size = UDim2.fromScale(1, whiteFrac),
	}):Play()

	local horizonY = flipped and whiteFrac or (1 - whiteFrac)
	local absCp = math.abs(cp or 0)
	local horizonCol = isMate and Color3.fromRGB(242, 190, 66)
		or (absCp >= 300 and Color3.fromRGB(224, 178, 72))
		or (absCp >= 80 and Color3.fromRGB(46, 196, 182))
		or Color3.fromRGB(118, 124, 138)
	TweenService:Create(EVALBAR.horizon, ti, {
		Position = UDim2.fromScale(0, horizonY),
		BackgroundColor3 = horizonCol,
	}):Play()

	local whiteBetter = isMate and (mate > 0) or ((cp or 0) >= 0)
	local atBottom = (whiteBetter and not flipped) or ((not whiteBetter) and flipped)
	EVALBAR.lastAtBottom = atBottom
	positionEvalBarLabels(atBottom, EVALBAR.lastVisTop, EVALBAR.lastVisBot)

	if isMate then
		EVALBAR.scoreLabel.TextColor3 = whiteBetter and Color3.fromRGB(146, 98, 10) or Color3.fromRGB(242, 190, 66)
	else
		EVALBAR.scoreLabel.TextColor3 = whiteBetter and Color3.fromRGB(24, 26, 32) or Color3.fromRGB(243, 244, 246)
	end
	EVALBAR.winPctLabel.TextColor3 = whiteBetter and Color3.fromRGB(82, 86, 98) or Color3.fromRGB(178, 182, 190)

	local wPctInt = math.clamp(math.floor(whiteWinPct + 0.5), 0, 100)
	local bPctInt = 100 - wPctInt
	local leadPct = whiteBetter and wPctInt or bPctInt
	local trailPct = 100 - leadPct

	if isMate then
		EVALBAR.scoreLabel.Text = "M" .. tostring(math.abs(mate))
		EVALBAR.winPctLabel.Text = "WIN"
	else
		local pawns = (cp or 0) / 100
		if math.abs(pawns) < 0.05 then
			EVALBAR.scoreLabel.Text = "0.0"
		elseif math.abs(pawns) >= 10 then
			EVALBAR.scoreLabel.Text = string.format("%+.0f", pawns)
		else
			EVALBAR.scoreLabel.Text = string.format("%+.1f", pawns)
		end
		EVALBAR.winPctLabel.Text = tostring(leadPct) .. "%"
	end

	local trailingFrac = whiteBetter and (1 - whiteFrac) or whiteFrac
	EVALBAR.oppPctLabel.Visible = (not isMate) and (trailingFrac >= 0.20)
	if EVALBAR.oppPctLabel.Visible then
		EVALBAR.oppPctLabel.TextColor3 = whiteBetter and Color3.fromRGB(168, 174, 186) or Color3.fromRGB(92, 96, 110)
		EVALBAR.oppPctLabel.Text = tostring(trailPct) .. "%"
	end

	if EVALBAR.tipTop and EVALBAR.tipSub then
		EVALBAR.tipTop.Text = string.format("Putih %d%%  ·  Hitam %d%%", wPctInt, bPctInt)
		if isMate then
			EVALBAR.tipSub.Text = string.format("Skakmat Paksa · %s M%d", (mate > 0) and "Putih" or "Hitam", math.abs(mate))
		else
			local tone = (absCp < 55) and "Seimbang"
				or (absCp < 160 and "Unggul tipis")
				or (absCp < 350 and "Unggul jelas")
				or "Menang telak"
			EVALBAR.tipSub.Text = string.format("Eval %s · %s", formatEvalText(cp, nil), tone)
		end
	end
end

-- ============================================================================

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

-- 6. SAFE AUTO-PLAY VIA REAL VIRTUAL INPUT CLICKS (PASSES u152, fromInput() & bl=0)
-- ============================================================================
-- Track Roblox window focus so AutoPlay NEVER clicks while alt-tabbed (Layer-5 bl focus safety)
trackConn(UserInputService.WindowFocusReleased:Connect(function()
	ClientCtx.WindowFocused = false
end))
trackConn(UserInputService.WindowFocused:Connect(function()
	ClientCtx.WindowFocused = true
end))

local function getSessionPly(sess)
	return (sess and type(sess.ucis) == "table") and #sess.ucis or 0
end

local function isSafeToSendInput()
	if not ClientCtx.WindowFocused then
		return false, "Focus"
	end
	if HUD.dragging then
		return false, "Dragging HUD"
	end
	if UserInputService:GetFocusedTextBox() ~= nil then
		return false, "Typing"
	end
	if UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
		return false, "Mouse Held"
	end
	return true, nil
end

local function isPointOverBadge(vpPoint, inset)
	local card = HUD.root
	if not card or not card.Visible then
		return false
	end
	local pos = card.AbsolutePosition + inset
	local sz = card.AbsoluteSize
	return vpPoint.X >= (pos.X - 6) and vpPoint.X <= (pos.X + sz.X + 6)
		and vpPoint.Y >= (pos.Y - 6) and vpPoint.Y <= (pos.Y + sz.Y + 6)
end

local function isPointOverMenu(vpPoint, inset)
	local mf = Window and Window.MainFrame
	if not mf or not mf.Visible or not Library or not Library.Toggled then
		return false
	end
	local mPos = mf.AbsolutePosition + inset
	local mSz = mf.AbsoluteSize
	return vpPoint.X >= (mPos.X - 6) and vpPoint.X <= (mPos.X + mSz.X + 6)
		and vpPoint.Y >= (mPos.Y - 6) and vpPoint.Y <= (mPos.Y + mSz.Y + 6)
end

local function ensureBoardUnoccluded(pFrom, pTo, inset)
	if not (isPointOverMenu(pFrom, inset) or isPointOverMenu(pTo, inset)) then
		return false
	end
	local mf = Window and Window.MainFrame
	if Library and type(Library.Toggle) == "function" then
		-- Hide instantly (bypass 0.3s fade animation during AutoPlay so VIM clicks never hit MainFrame)
		local prevAnim = Library.Animations and Library.Animations.ToggleWindow
		if Library.Animations then
			Library.Animations.ToggleWindow = false
		end
		pcall(function()
			Library:Toggle(false)
		end)
		if Library.Animations then
			Library.Animations.ToggleWindow = prevAnim
		end
	end
	-- Wait 1 frame (and up to 0.36s if a prior fade tween was already running)
	pcall(function()
		RunService.RenderStepped:Wait()
	end)
	if mf then
		local waitHideUntil = os.clock() + 0.36
		while mf.Visible and ClientCtx.Alive and os.clock() < waitHideUntil do
			task.wait(0.02)
		end
	end
	if not ClientCtx.MenuAutoHiddenNotified then
		ClientCtx.MenuAutoHiddenNotified = true
		pcall(function()
			Library:Notify({
				Title = "Menu Auto-Hidden",
				Description = "BeverlyHub hid to avoid blocking Auto Play clicks. Press RightShift to reopen.",
				Time = 3.5,
			})
		end)
	end
	return true
end

local function sendSafeClick(viewportX, viewportY, fast)
	local ok, vim = pcall(function()
		return game:GetService("VirtualInputManager")
	end)
	if not ok or not vim then
		return false
	end
	local waitMin = fast and 0.012 or 0.030
	local waitSpan = fast and 0.010 or 0.040
	local okMove = pcall(function()
		vim:SendMouseMoveEvent(viewportX, viewportY, game)
	end)
	if not okMove then
		return false
	end
	task.wait(waitMin + math.random() * waitSpan)
	local okDown = pcall(function()
		vim:SendMouseButtonEvent(viewportX, viewportY, 0, true, game, 1)
	end)
	if not okDown then
		return false
	end
	task.wait(waitMin + math.random() * waitSpan)
	local okUp = pcall(function()
		vim:SendMouseButtonEvent(viewportX, viewportY, 0, false, game, 1)
	end)
	return okUp == true
end

local function randTriangular(lo, hi)
	if hi <= lo then
		return lo
	end
	local u = (math.random() + math.random()) * 0.5
	return lo + u * (hi - lo)
end

local function computeSmartAutoDelay(session, res)
	local kind = session.kind
	local isFarmThrow = (CONFIG.AutoFarm and ClientCtx.Farm.throwArmed == true and (ClientCtx.Farm.phase == "blunder" or ClientCtx.Farm.phase == "weak"))
	local turbo = (not isFarmThrow) and CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and kind == "online"
	local suspect = (not isFarmThrow) and CONFIG.AntiEngineTurbo and ClientCtx.Opp.suspect and kind == "online"
	local lo = math.min(CONFIG.AutoDelayMin or 1.0, CONFIG.AutoDelayMax or 5.0)
	local hi = math.max(CONFIG.AutoDelayMin or 1.0, CONFIG.AutoDelayMax or 5.0)
	local msLeft = (kind == "online" and session.myColor) and getLiveClockMs(session, session.myColor) or nil
	local oppMsLeft = (kind == "online" and session.myColor) and getLiveClockMs(session, -session.myColor) or nil
	local baseMs = (kind == "online") and ClientCtx.Opp.baseMs or nil
	local isBullet = (baseMs ~= nil and baseMs <= 120000)

	if isFarmThrow then
		local tcScale = baseMs and math.clamp(baseMs / 180000, 0.30, 1.0) or 1.0
		local fLo = math.max(0.45, lo * tcScale * 0.85)
		local fHi = math.max(fLo + 0.35, math.min(hi * tcScale, 4.2))
		local t = randTriangular(fLo, fHi)
		if msLeft and msLeft < 15000 then
			t = math.min(t, 0.45)
		elseif msLeft and msLeft < 30000 then
			t = math.min(t, 1.10)
		end
		return t, (ClientCtx.Farm.phase == "weak") and "Farm Weak" or "Farm Blunder"
	end

	if turbo then
		local fastHi = (msLeft and msLeft < 12000) and 0.22 or 0.32
		return randTriangular(0.08, fastHi), (msLeft and msLeft < 12000) and "Turbo Scramble" or "Turbo"
	end
	if msLeft and msLeft < 12000 then
		return randTriangular(0.08, 0.22), "Scramble"
	end
	if kind == "puzzle" or kind == "rush" then
		-- Respect user AutoDelayMin/Max in Puzzle/Rush (no artificial 0.25-0.90s speed clamp)
		return randTriangular(lo, hi), "Puzzle"
	end

	-- Scale middlegame AutoDelayMin/Max smoothly by time control (1+0 -> 0.33x, 2+1 -> 0.67x, 3+0+ -> 1.0x)
	local tcScale = baseMs and math.clamp(baseMs / 180000, 0.30, 1.0) or 1.0
	local effLo = (kind == "online") and math.max(0.18, lo * tcScale) or lo
	local effHi = (kind == "online") and math.max(effLo + 0.08, hi * tcScale) or hi

	local target = randTriangular(effLo, effHi)
	local phaseTag = "Normal"
	local isForcedMate = (res.mate ~= nil and math.abs(res.mate) <= 2)
	local onlyOneLegal = false
	local isRecapture = false
	local isOpening = false

	if CONFIG.SmartDelay and session.engine then
		local ply = getSessionPly(session)
		local fullMove = math.floor(ply / 2) + 1
		local fen = session.engine:getFen()
		local totalPieces = countFenPieces(fen)

		-- Detect forced single legal move (quick check)
		pcall(function()
			local b = PureChess.new(fen)
			local legal = b:legalMoves()
			if #legal == 1 then
				onlyOneLegal = true
			end
		end)

		-- Detect immediate recapture on opponent's last destination square
		local lastOppUci = (ply >= 1 and type(session.ucis) == "table") and session.ucis[ply] or nil
		isRecapture = (type(lastOppUci) == "string" and #lastOppUci >= 4 and type(res.best) == "string" and #res.best >= 4)
			and (string.sub(lastOppUci, 3, 4) == string.sub(res.best, 3, 4))
		isOpening = (CONFIG.FastOpeningMoves > 0 and fullMove <= CONFIG.FastOpeningMoves)

		if isForcedMate or onlyOneLegal then
			-- Instant forced mate or only legal move
			target = randTriangular(math.min(effLo, 0.18), math.min(effHi, 0.55))
			phaseTag = onlyOneLegal and "Forced" or "Mate Snap"
		elseif isOpening then
			-- Opening book / theory phase: fast & natural slight ramp from move 1 to N
			local progress = (fullMove - 1) / math.max(1, CONFIG.FastOpeningMoves)
			local openLo = math.min(effLo, (0.22 + progress * 0.12) * math.max(0.65, tcScale))
			local openHi = math.min(effHi, (0.62 + progress * 0.32) * math.max(0.65, tcScale))
			target = randTriangular(openLo, math.max(openLo + 0.05, openHi))
			phaseTag = "Opening #" .. tostring(fullMove)
		elseif totalPieces <= (CONFIG.EndgamePieces or 10) then
			-- Simplified endgame speedup
			if totalPieces <= 6 then
				target = randTriangular(math.min(effLo, 0.16), math.min(effHi, 0.48))
			else
				target = randTriangular(math.min(effLo, 0.22), math.min(effHi, 0.78))
			end
			phaseTag = "Endgame · " .. tostring(totalPieces) .. " pcs"
		elseif isRecapture then
			-- Natural quick recapture in middlegame
			target = math.max(0.28, randTriangular(effLo, effHi) * 0.48)
			phaseTag = "Recapture"
		else
			-- Complexity-aware Middlegame: correlate think time with tactical sharpness (pvGapCp & evalSwing)
			local mid = 0.65 * randTriangular(effLo, effHi) + 0.35 * (effLo + math.random() * math.max(0.04, effHi - effLo))
			local pvGap = res.pvGapCp
			local evalSwing = res.evalSwing or 0
			local isQuietSharp = (not suspect) and (not res.isCapture) and ((pvGap ~= nil and pvGap >= 55 and pvGap <= 280) or evalSwing >= 140)
			local isCalm = (pvGap ~= nil and pvGap <= 18 and evalSwing < 55)

			if isQuietSharp then
				target = math.min(effHi + 2.6 * tcScale, mid * randTriangular(1.25, 1.65))
				phaseTag = "Deep Think"
			elseif isCalm then
				target = math.max(effLo * 0.72, mid * randTriangular(0.68, 0.92))
				phaseTag = "Calm Mid"
			else
				target = mid
				phaseTag = "Middlegame"
			end
		end
	end

	-- Early Suspect tier: disable Deep Think (above) and cap total delay <= 0.90s!
	if suspect then
		if target > 0.90 then
			target = randTriangular(0.35, 0.90)
			phaseTag = "Suspect Pace"
		end
	end

	-- Monotonic online clock safety cap (zero 60s inversion jump)
	local safetyCap = 12.0
	if msLeft then
		local secLeft = msLeft / 1000
		if secLeft < 12 then
			safetyCap = 0.24
		elseif secLeft < 15 then
			safetyCap = 0.32
		elseif secLeft < 30 then
			safetyCap = math.clamp(secLeft * 0.028, 0.32, 0.85)
		elseif secLeft < 120 then
			safetyCap = math.max(0.85, secLeft * 0.04)
		end
		target = math.min(target, safetyCap)
	end

	-- Max Clock Lead Cap (anti-sus pacing: keeps remaining clock at most ~N sec ahead of opponent)
	-- Excluded on Bullet, openings, forced moves, recaptures, forced mates, Suspect, Engine, and Turbo!
	local leadCap = CONFIG.MaxClockLead or 30
	if leadCap > 0
		and msLeft
		and oppMsLeft
		and not isBullet
		and not onlyOneLegal
		and not isRecapture
		and not isOpening
		and not isForcedMate
		and not suspect
		and not (ClientCtx.Opp.engineDetected and not ClientCtx.Opp.spectatorPaused)
	then
		local mySec = msLeft / 1000
		local oppSec = oppMsLeft / 1000
		local leadSec = mySec - oppSec

		if leadSec > 0 and mySec >= 42 then
			local safeBleedBudget = math.max(0, mySec - 35)
			local maxThink = math.min(12.0, safeBleedBudget, safetyCap * 2.5)
			local cushionStart = math.max(1, leadCap - 7)
			if leadSec > leadCap then
				local excess = leadSec - leadCap
				local bleed = excess * randTriangular(0.55, 0.90) + randTriangular(0.4, 1.8)
				target = math.min(maxThink, math.max(target + bleed * 0.55, bleed))
				phaseTag = string.format("Lead Cap (+%ds)", math.floor(leadSec + 0.5))
			elseif leadSec >= cushionStart and mySec >= 55 then
				local span = math.max(1, leadCap - cushionStart)
				local closeness = math.clamp((leadSec - cushionStart) / span, 0, 1)
				local cushion = closeness * randTriangular(0.5, 1.9)
				target = math.min(maxThink, target + cushion)
			end
		end
	end

	return target, phaseTag
end

local function findPromoChoiceButton(col, desiredPromo, pToScreen, inset)
	if not col then
		return nil
	end
	local promoId = (desiredPromo and desiredPromo ~= 0) and desiredPromo or 5
	local byId = col:FindFirstChild("Choice" .. tostring(promoId))
	if byId and byId:IsA("GuiObject") and byId.Visible then
		return byId
	end

	local buttons = {}
	for _, child in ipairs(col:GetChildren()) do
		if child:IsA("GuiObject") and child.Visible and child.Name ~= "Cancel" and child.AbsoluteSize.X > 4 and child.AbsoluteSize.Y > 4 then
			local center = child.AbsolutePosition + inset + child.AbsoluteSize * 0.5
			local dist = pToScreen and (center - pToScreen).Magnitude or 0
			table.insert(buttons, { obj = child, dist = dist })
		end
	end
	if #buttons == 0 then
		return nil
	end
	table.sort(buttons, function(a, b)
		return a.dist < b.dist
	end)

	-- Live BoardView order from pTo inward: { 5 (Queen), 2 (Knight), 4 (Rook), 3 (Bishop) }
	local promoRank = { [5] = 1, [2] = 2, [4] = 3, [3] = 4 }
	local idx = math.clamp(promoRank[promoId] or 1, 1, #buttons)
	return buttons[idx].obj
end

local function waitPromoButtonReady(btn, sqPx, maxWaitSec, checkAbortFn)
	local deadline = os.clock() + (maxWaitSec or 0.26)
	local minSz = math.max(12, (sqPx or 40) * 0.72)
	while os.clock() < deadline do
		if checkAbortFn and checkAbortFn() then
			return false
		end
		if not btn or not btn.Parent or not btn.Visible then
			return false
		end
		local popScale = btn:FindFirstChild("PopScale")
		local scaleOk = (not popScale) or (not popScale:IsA("UIScale")) or (popScale.Scale >= 0.85)
		if scaleOk and btn.AbsoluteSize.X >= minSz and btn.AbsoluteSize.Y >= minSz then
			return true
		end
		task.wait(0.02)
	end
	return btn ~= nil and btn.Parent ~= nil and btn.Visible
end

local function clickPromoChoice(btn, sqPx, fastClick, checkAbortFn)
	if not btn or not btn.Parent or not isSafeToSendInput() then
		return false
	end
	if not waitPromoButtonReady(btn, sqPx, 0.26, checkAbortFn) then
		return false
	end
	if not btn.Parent or not isSafeToSendInput() then
		return false
	end
	local pInset = GuiService:GetGuiInset()
	local pj = math.min(btn.AbsoluteSize.X, btn.AbsoluteSize.Y) * 0.12
	local pc = btn.AbsolutePosition + pInset + btn.AbsoluteSize * 0.5
	ensureBoardUnoccluded(pc, pc, pInset)
	if isPointOverBadge(pc, pInset) and HUD.root then
		HUD.tempHiddenForClick = true
		HUD.root.Visible = false
		pcall(function() RunService.RenderStepped:Wait() end)
	end
	local ok = sendSafeClick(
		pc.X + (math.random() * 2 - 1) * pj,
		pc.Y + (math.random() * 2 - 1) * pj,
		fastClick
	)
	HUD.tempHiddenForClick = false
	return ok
end

performSafeAutoMove = function(session, res, expectedKey)
	if ClientCtx.AutoPending or not CONFIG.AutoPlay or not ClientCtx.Alive then
		return
	end
	if ClientCtx.Farm.resignPending or ClientCtx.Farm.phase == "resigning" then
		return
	end
	if os.clock() < (ClientCtx.AutoRetryAfter or 0) then
		return
	end
	if not session or session.over or not session:isMyTurn() then
		return
	end
	local kind = session.kind
	if kind ~= "online" and kind ~= "bot" and kind ~= "puzzle" and kind ~= "rush" and kind ~= "tutorial" then
		return
	end
	if kind == "puzzle" and CONFIG.AutoNextPuzzle and session.pz and (session.pz.done or session.pz.missed or session.pz.wrong or session.pz.msg == "wrong") then
		return
	end
	local app = ClientCtx.App
	local board = app and app.board or ClientCtx.Board
	if not board or not board.frame or not board.frame.Visible or not board.interactive or board.frame.AbsoluteSize.X < 80 then
		return
	end
	if app and type(app.fullPage) == "function" then
		local okFull, isFull = pcall(app.fullPage)
		if okFull and isFull then
			return
		end
	end
	if not res or not res.fromSq or not res.toSq then
		return
	end

	ClientCtx.AutoGen += 1
	local myAutoGen = ClientCtx.AutoGen
	ClientCtx.AutoPending = true
	ClientCtx.AutoPendingAt = os.clock()
	ClientCtx.LastAutoKey = expectedKey

	task.spawn(function()
		local function isStaleAuto()
			return (not ClientCtx.Alive) or (not CONFIG.AutoPlay) or (ClientCtx.AutoGen ~= myAutoGen) or (ClientCtx.LastKey ~= expectedKey)
		end

		local turbo = CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and kind == "online"
		local liveMsInit = (kind == "online" and session.myColor) and getLiveClockMs(session, session.myColor) or nil
		local isFastInit = turbo or (liveMsInit ~= nil and liveMsInit < 12000)
		local targetTotal, phaseTag = computeSmartAutoDelay(session, res)
		local spent = (res.ms or 0) / 1000
		local clickOverhead = isFastInit and 0.095 or 0.24
		local minAfterArrow = isFastInit and 0.03 or 0.10
		local waitSec = math.max(minAfterArrow, targetTotal - spent - clickOverhead)

		-- On move 1 (ply <= 1: both White & Black) or immediately after Watchdog #0 page switch,
		-- ensure game-start board transition/flip has settled before clicking!
		local plyNow = getSessionPly(session)
		local nowT = os.clock()
		if plyNow <= 1 and ClientCtx.SessionStartedAt > 0 then
			local anchor = math.max(ClientCtx.SessionStartedAt, ClientCtx.LastPageSwitchAt or 0)
			local settleNeed = 0.40 - (nowT - anchor)
			if settleNeed > waitSec then
				waitSec = settleNeed
			end
		elseif (ClientCtx.LastPageSwitchAt or 0) > 0 then
			local pageSettle = 0.40 - (nowT - ClientCtx.LastPageSwitchAt)
			if pageSettle > waitSec then
				waitSec = pageSettle
			end
		end

		ClientCtx.AutoExpectedWait = waitSec
		if Window and type(Window.SetScriptStatus) == "function" then
			pcall(Window.SetScriptStatus, Window, "Auto · " .. phaseTag, string.format("%s · %.2fs", res.san or res.best, waitSec))
		end

		local endAt = os.clock() + waitSec
		while os.clock() < endAt do
			if isStaleAuto() then
				if ClientCtx.AutoGen == myAutoGen then
					ClientCtx.AutoPending = false
				end
				return
			end
			-- If Turbo activates mid-wait, cut remaining wait immediately!
			if CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and kind == "online" and (endAt - os.clock()) > 0.14 then
				endAt = os.clock() + 0.06
			end
			task.wait(0.03)
		end

		-- Refresh turbo & fastClick ClientCtx AFTER wait loop so mid-wait Turbo gets fast clicks immediately!
		turbo = CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and kind == "online"
		local liveMsAfter = (kind == "online" and session.myColor) and getLiveClockMs(session, session.myColor) or nil
		local fastClick = turbo or (liveMsAfter ~= nil and liveMsAfter < 12000)

		-- Verified click loop (up to 3 attempts; clears LastAutoKey with backoff if clicks did not register!)
		local targetPly = getSessionPly(session)
		local moveRegistered = false
		local attempt = 0
		while attempt < 3 do
			local curApp = ClientCtx.App
			if isStaleAuto() or not curApp or curApp.session ~= session or session.over or not session:isMyTurn() then
				moveRegistered = true
				break
			end
			if getSessionPly(session) ~= targetPly then
				moveRegistered = true
				break
			end

			-- Pause cleanly if unfocused / typing / holding mouse button (protects Layer-5 bl=0!)
			local safeIn, pauseWhy = isSafeToSendInput()
			if not safeIn then
				ClientCtx.AutoPendingAt = os.clock()
				if Window and type(Window.SetScriptStatus) == "function" then
					pcall(Window.SetScriptStatus, Window, "Auto · Paused", pauseWhy or "Waiting")
				end
				task.wait(0.08)
				continue
			end

			-- Re-check fullPage() inside retry loop before clicking!
			if type(curApp.fullPage) == "function" then
				local okFull, isFull = pcall(curApp.fullPage)
				if okFull and isFull then
					ClientCtx.AutoPendingAt = os.clock()
					task.wait(0.14)
					continue
				end
			end

			local curBoard = curApp.board
			local f = curBoard and curBoard.frame
			if not f or not f.Visible or not curBoard.interactive or f.AbsoluteSize.X < 80 then
				task.wait(0.14)
				continue
			end

			attempt += 1
			local inset = GuiService:GetGuiInset()
			local sqPx = f.AbsoluteSize.X / 8
			local jitter = sqPx * 0.11
			local pFrom = f.AbsolutePosition + inset + sqCenterLocal(res.fromSq, curBoard.flipped, sqPx)
			local pTo = f.AbsolutePosition + inset + sqCenterLocal(res.toSq, curBoard.flipped, sqPx)

			local existingCol = curBoard.overlayLayer and curBoard.overlayLayer:FindFirstChild("PromoColumn")
			local existingPromoBtn = existingCol and findPromoChoiceButton(existingCol, (res.promo and res.promo ~= 0) and res.promo or 5, pTo, inset) or nil
			if existingPromoBtn and isSafeToSendInput() then
				local function abortPromo()
					return (not ClientCtx.Alive) or (ClientCtx.AutoGen ~= myAutoGen) or (curApp.session ~= session) or session.over or (getSessionPly(session) ~= targetPly)
				end
				if clickPromoChoice(existingPromoBtn, sqPx, fastClick, abortPromo) then
					ClientCtx.LastAutoClickAt = os.clock()
				end
				local verifyUntil = os.clock() + (fastClick and 0.22 or 0.36)
				while os.clock() < verifyUntil do
					if not ClientCtx.Alive or ClientCtx.AutoGen ~= myAutoGen or curApp.session ~= session or session.over or getSessionPly(session) ~= targetPly or not session:isMyTurn() then
						moveRegistered = true
						break
					end
					task.wait(0.03)
				end
				if moveRegistered or getSessionPly(session) ~= targetPly or not session:isMyTurn() or session.over then
					moveRegistered = true
					break
				end
				continue
			end

			if attempt > 1 and type(curBoard.deselect) == "function" then
				pcall(function() curBoard:deselect() end)
				task.wait(0.04)
			end

			-- Never click BeverlyHub's own MainFrame: auto-hide cleanly and re-sample coordinates
			if ensureBoardUnoccluded(pFrom, pTo, inset) then
				if isStaleAuto() or curApp.session ~= session or getSessionPly(session) ~= targetPly then
					moveRegistered = true
					break
				end
				inset = GuiService:GetGuiInset()
				sqPx = f.AbsoluteSize.X / 8
				jitter = sqPx * 0.11
				pFrom = f.AbsolutePosition + inset + sqCenterLocal(res.fromSq, curBoard.flipped, sqPx)
			end

			-- If user dragged the Tactical HUD directly over pFrom/pTo, hide it for the click instant
			if (isPointOverBadge(pFrom, inset) or isPointOverBadge(pTo, inset)) and HUD.root then
				HUD.tempHiddenForClick = true
				HUD.root.Visible = false
				pcall(function() RunService.RenderStepped:Wait() end)
			end

			local okFrom = sendSafeClick(
				pFrom.X + (math.random() * 2 - 1) * jitter,
				pFrom.Y + (math.random() * 2 - 1) * jitter,
				fastClick
			)
			if not okFrom then
				HUD.tempHiddenForClick = false
				task.wait(0.08)
				continue
			end

			-- Refresh fastClick again & brief human piece-hold pause in non-Turbo middlegame
			turbo = CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive and kind == "online"
			local msCheck = (kind == "online" and session.myColor) and getLiveClockMs(session, session.myColor) or 60000
			fastClick = turbo or (msCheck ~= nil and msCheck < 12000)

			local clickPause = fastClick
				and (0.022 + math.random() * 0.020)
				or (0.075 + math.random() * 0.065)
			if not fastClick and not ClientCtx.Opp.suspect and plyNow >= 8 and attempt == 1 and math.random() < 0.22 then
				if msCheck and msCheck > 30000 then
					clickPause += 0.16 + math.random() * 0.34
				end
			end
			task.wait(clickPause)

			if isStaleAuto() or curApp.session ~= session or session.over or getSessionPly(session) ~= targetPly or not session:isMyTurn() then
				HUD.tempHiddenForClick = false
				moveRegistered = true
				break
			end
			if not isSafeToSendInput() then
				HUD.tempHiddenForClick = false
				if type(curBoard.deselect) == "function" then
					pcall(function() curBoard:deselect() end)
				end
				attempt = math.max(0, attempt - 1)
				continue
			end
			if type(curApp.fullPage) == "function" then
				local okFull2, isFull2 = pcall(curApp.fullPage)
				if okFull2 and isFull2 then
					HUD.tempHiddenForClick = false
					if type(curBoard.deselect) == "function" then
						pcall(function() curBoard:deselect() end)
					end
					continue
				end
			end

			-- Recompute fresh pTo + inset after clickPause (guards against resize/reposition)
			local f2 = curApp.board and curApp.board.frame
			if not f2 or not f2.Visible or f2.AbsoluteSize.X < 80 then
				HUD.tempHiddenForClick = false
				continue
			end
			local inset2 = GuiService:GetGuiInset()
			local sqPx2 = f2.AbsoluteSize.X / 8
			local jitter2 = sqPx2 * 0.11
			pTo = f2.AbsolutePosition + inset2 + sqCenterLocal(res.toSq, curApp.board.flipped, sqPx2)
			ensureBoardUnoccluded(pTo, pTo, inset2)
			if not HUD.tempHiddenForClick and isPointOverBadge(pTo, inset2) and HUD.root then
				HUD.tempHiddenForClick = true
				HUD.root.Visible = false
				pcall(function() RunService.RenderStepped:Wait() end)
			end

			local okTo = sendSafeClick(
				pTo.X + (math.random() * 2 - 1) * jitter2,
				pTo.Y + (math.random() * 2 - 1) * jitter2,
				fastClick
			)
			HUD.tempHiddenForClick = false
			if not okTo then
				task.wait(0.08)
				continue
			end
			ClientCtx.LastAutoClickAt = os.clock()

			-- Handle manual promotion popup if it opens (poll up to 0.55s and wait for PopScale settle)
			if res.promo and res.promo ~= 0 and curBoard.overlayLayer then
				local promoDeadline = os.clock() + 0.55
				local promoBtn = nil
				local function abortPromo()
					return (not ClientCtx.Alive) or (ClientCtx.AutoGen ~= myAutoGen) or (curApp.session ~= session) or session.over or (getSessionPly(session) ~= targetPly)
				end
				while os.clock() < promoDeadline and ClientCtx.Alive and ClientCtx.AutoGen == myAutoGen do
					if curApp.session ~= session or session.over or getSessionPly(session) ~= targetPly then
						break
					end
					local col = curBoard.overlayLayer:FindFirstChild("PromoColumn")
					if col then
						local pInsetNow = GuiService:GetGuiInset()
						local fNow = curApp.board and curApp.board.frame
						local pToNow = (fNow and fNow.AbsoluteSize.X >= 80)
							and (fNow.AbsolutePosition + pInsetNow + sqCenterLocal(res.toSq, curBoard.flipped, fNow.AbsoluteSize.X / 8))
							or pTo
						local found = findPromoChoiceButton(col, res.promo, pToNow, pInsetNow)
						if found then
							promoBtn = found
							break
						end
					end
					task.wait(0.025)
				end
				if promoBtn and promoBtn.Parent and isSafeToSendInput() then
					clickPromoChoice(promoBtn, sqPx2, fastClick, abortPromo)
				end
			end

			-- Verify move registered before finishing
			local verifyUntil = os.clock() + (fastClick and 0.22 or 0.36)
			while os.clock() < verifyUntil do
				if not ClientCtx.Alive or ClientCtx.AutoGen ~= myAutoGen or curApp.session ~= session or session.over or getSessionPly(session) ~= targetPly or not session:isMyTurn() then
					moveRegistered = true
					break
				end
				task.wait(0.03)
			end
			if moveRegistered or getSessionPly(session) ~= targetPly or not session:isMyTurn() or session.over then
				moveRegistered = true
				break
			end
		end

		-- CRITICAL START-OF-GAME RECOVERY: If board/intro ate all 3 clicks, unlock LastAutoKey so watchdog retries!
		if not moveRegistered
			and ClientCtx.Alive
			and ClientCtx.AutoGen == myAutoGen
			and ClientCtx.App
			and ClientCtx.App.session == session
			and not session.over
			and session:isMyTurn()
			and getSessionPly(session) == targetPly
		then
			ClientCtx.LastAutoKey = ""
			ClientCtx.AutoRetryAfter = os.clock() + 0.55
		end
		if ClientCtx.AutoGen == myAutoGen then
			HUD.tempHiddenForClick = false
			ClientCtx.AutoPending = false
		end
	end)
end

-- ============================================================================
-- 7. MAIN WATCHER & RENDER LOOP
-- ============================================================================
local function connectToRoChess()
	local chessClient = ReplicatedStorage:FindFirstChild("ChessClient")
	if not chessClient then return false end
	local appMod = chessClient:FindFirstChild("App")
	if not appMod then return false end
	local ok, app = pcall(require, appMod)
	if not ok or type(app) ~= "table" then return false end
	ClientCtx.App = app
	ClientCtx.Board = app.board
	return true
end

local function isBoardRenderable()
	local app = ClientCtx.App
	if not app or not app.board or not app.board.frame then
		return false
	end
	if not app.board.frame.Visible then
		return false
	end
	if type(app.fullPage) == "function" then
		local ok, isFull = pcall(app.fullPage)
		if ok and isFull then
			return false
		end
	end
	local sess = app.session
	if not sess or sess.kind == "idle" then
		return false
	end
	return true
end

local function resolveMoveAccentColor(sess, res)
	if res and res.mate and res.mate ~= 0 then
		return BADGE_COLORS.mate
	end
	if not CONFIG.DynamicModeColors then
		return CONFIG.ArrowColor or THEME.Accent
	end
	if res and res.source == "FarmBlunder" then
		return BADGE_COLORS.farm
	end
	if CONFIG.AutoFarm and ClientCtx.Farm.throwArmed and ClientCtx.Farm.phase ~= "opening" and ClientCtx.Farm.phase ~= "idle" then
		return BADGE_COLORS.farm
	end
	if CONFIG.AntiEngineTurbo and sess and sess.kind == "online" then
		if ClientCtx.Opp.turboActive then
			return BADGE_COLORS.turbo
		elseif ClientCtx.Opp.suspect then
			return BADGE_COLORS.suspect
		end
	end
	local k = res and res.engineKind
	if k and BADGE_COLORS[k] then
		return BADGE_COLORS[k]
	end
	return CONFIG.ArrowColor or THEME.Accent
end

local function renderOverlay()
	local app = ClientCtx.App
	local board = app and app.board
	local sess = app and app.session
	local show = CONFIG.Enabled and isBoardRenderable() and board and board.frame and board.frame.AbsoluteSize.X > 40

	-- Expressive Coach HUD visibility + idle breathing / blink animation
	if HUD.root then
		local showHud = CONFIG.Enabled and CONFIG.ShowEngineBadge and (not HUD.tempHiddenForClick)
			and (show or (CONFIG.AutoFarm and app ~= nil and app.profile ~= nil))
		HUD.root.Visible = showHud
		if showHud then
			HUD.tickAnim(os.clock())
		end
	end

	if not show then
		boardProxy.Visible = false
		if EVALBAR.frame then EVALBAR.frame.Visible = false end
		if EVALBAR.tooltip then EVALBAR.tooltip.Visible = false end
		return
	end

	local f = board.frame
	local pos = f.AbsolutePosition
	local sz = f.AbsoluteSize
	local sqPx = sz.X / 8
	local flipped = board.flipped == true

	boardProxy.Visible = true
	boardProxy.Position = UDim2.fromOffset(pos.X, pos.Y)
	boardProxy.Size = UDim2.fromOffset(sz.X, sz.Y)

	-- Broadcast Eval & Win-Chance Bar (hide if game's native evalBar is already shown)
	local nativeEvalOn = app.evalBar and app.evalBar.Visible
	if CONFIG.ShowEvalBar and not nativeEvalOn and EVALBAR.frame then
		local barW = (pos.X >= 38) and 28 or 24
		local barX = math.max(4, pos.X - barW - 6)
		EVALBAR.frame.Visible = true
		EVALBAR.frame.Size = UDim2.fromOffset(barW, sz.Y)
		EVALBAR.frame.Position = UDim2.fromOffset(barX, pos.Y)

		-- Clamp score/win% inside visible screen bounds so tall/bottom-clipped boards stay 100% readable
		local cam = workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
		local inset = GuiService:GetGuiInset()
		local visTop = math.max(0, -pos.Y)
		local visBot = math.min(sz.Y, vp.Y - inset.Y - pos.Y)
		if math.abs(visTop - EVALBAR.lastVisTop) >= 2 or math.abs(visBot - EVALBAR.lastVisBot) >= 2 then
			EVALBAR.lastVisTop = visTop
			EVALBAR.lastVisBot = visBot
			positionEvalBarLabels(EVALBAR.lastAtBottom, visTop, visBot)
		end

		if EVALBAR.tooltip then
			local tipY = math.clamp(pos.Y + math.floor((visTop + visBot) * 0.5) - 21, 8, math.max(8, vp.Y - inset.Y - 50))
			EVALBAR.tooltip.Position = UDim2.fromOffset(barX + barW + 8, tipY)
			EVALBAR.tooltip.Visible = EVALBAR.hovered
		end
		if ClientCtx.LastEvalFlip ~= flipped then
			ClientCtx.LastEvalFlip = flipped
			local evCp = (ClientCtx.CurrentResult and ClientCtx.CurrentResult.evalCp) or ClientCtx.EvalWhiteCp or 0
			local evMate = (ClientCtx.CurrentResult and ClientCtx.CurrentResult.mate) or ClientCtx.EvalMate
			updateEvalBarVisual(evCp, evMate, flipped)
		end
	else
		if EVALBAR.frame then EVALBAR.frame.Visible = false end
		if EVALBAR.tooltip then EVALBAR.tooltip.Visible = false end
	end

	local res = ClientCtx.CurrentResult
	local validForTurn = res ~= nil
		and (not sess.over)
		and (not CONFIG.OnlyMyTurn or sess.myColor == nil or sess:isMyTurn())

	if not validForTurn then
		clearArrows()
		hlFromFrame.Visible = false
		hlToFrame.Visible = false
		promoBadge.Visible = false
		return
	end

	-- Dynamic per-engine/mode highlight & arrow color (or custom ArrowColor when Dynamic Mode Colors is off)
	local accentColor = resolveMoveAccentColor(sess, res)
	if CONFIG.ShowHighlights and res.fromSq and res.toSq then
		local fc, fr = sqColRow(res.fromSq, flipped)
		local tc, tr = sqColRow(res.toSq, flipped)
		hlFromFrame.Position = UDim2.fromScale(fc / 8, fr / 8)
		hlToFrame.Position = UDim2.fromScale(tc / 8, tr / 8)
		hlFromFrame.BackgroundColor3 = accentColor
		hlToFrame.BackgroundColor3 = accentColor
		hlFromStroke.Color = accentColor
		hlToStroke.Color = accentColor
		hlFromFrame.Visible = true
		hlToFrame.Visible = true
	else
		hlFromFrame.Visible = false
		hlToFrame.Visible = false
	end

	-- Redraw arrows only when result, color, or board layout changed
	local arrowSig = table.concat({
		tostring(res.fromSq), tostring(res.toSq),
		tostring(res.ponderFrom), tostring(res.ponderTo),
		tostring(flipped), tostring(math.floor(sqPx)),
		tostring(CONFIG.ShowArrows), tostring(CONFIG.ShowPonder),
		tostring(res.mate), tostring(accentColor),
	}, "|")
	if ClientCtx.LastArrowSig ~= arrowSig then
		clearArrows()
		ClientCtx.LastArrowSig = arrowSig
		if CONFIG.ShowArrows then
			if CONFIG.ShowPonder and res.ponderFrom and res.ponderTo then
				drawBoardArrow(res.ponderFrom, res.ponderTo, flipped, sqPx, THEME.Amber, 0.56, 2)
			end
			drawBoardArrow(res.fromSq, res.toSq, flipped, sqPx, accentColor, 0.14, 3)
		end
	end

	-- Promotion badge
	if CONFIG.ShowArrows and res.promoChar and res.toSq then
		local tc, tr = sqColRow(res.toSq, flipped)
		promoBadge.Position = UDim2.fromOffset((tc + 1) * sqPx - 3, tr * sqPx + 3)
		promoBadge.Text = "=" .. res.promoChar
		promoBadge.Visible = true
	else
		promoBadge.Visible = false
	end
end

local function setUiLabel(name, text)
	local lbl = Library and Library.Labels and Library.Labels[name]
	if lbl and type(lbl.SetText) == "function" then
		lbl:SetText(text)
	end
end

local function setPulseStatus(status, detail)
	if Window and type(Window.SetScriptStatus) == "function" then
		pcall(Window.SetScriptStatus, Window, status, detail)
	end
end

local function computeLiveFyi(sess, res, thinking)
	local now = os.clock()
	local f = ClientCtx.Farm
	local o = ClientCtx.Opp

	-- 1. Idle / Lobby / Breather
	if not sess or sess.kind == "idle" or not sess.engine then
		if CONFIG.AutoFarm then
			if f.breakUntil > now then
				return "sleepy", string.format("Ngopi dulu %.0fd biar kelihatan istirahat natural sebelum cari match baru.", f.breakUntil - now), BADGE_COLORS.fallback
			elseif not ClientCtx.WindowFocused then
				return "sleepy", "Window lagi gak fokus — Auto-Farm aku pause bentar biar aman.", BADGE_COLORS.fallback
			else
				local b = Farm.getBucket and Farm.getBucket(f.activeClass)
				if b then
					return "calm", string.format("Lagi antre match otomatis · siklus +%d/%d Elo (Net %+d).", b.eloGainedSinceLoss, b.nextLossTargetElo, b.netElo), BADGE_COLORS.farm
				end
			end
		end
		return "sleepy", "Siap nemenin main! Kartu ini bisa di-drag bebas (double-click reset).", BADGE_COLORS.idle
	end

	if sess.over then
		if CONFIG.AutoFarm and f.breakUntil > now then
			return "sleepy", string.format("Match beres! Rehat %.0fd dulu sebelum lanjut antre.", f.breakUntil - now), BADGE_COLORS.fallback
		end
		return "calm", "Match kelar! Cek papan atau langsung gas ronde berikutnya.", BADGE_COLORS.idle
	end

	local myColor = sess.myColor or (sess.engine.side or 1)
	local evalCp = (res and res.evalCp) or ClientCtx.EvalWhiteCp or 0
	local mateVal = (res and res.mate) or ClientCtx.EvalMate
	local myEval = evalCp * myColor
	local myMate = mateVal and (mateVal * myColor) or nil
	local ply = getSessionPly(sess)
	local fullMove = math.floor(ply / 2) + 1
	local fen = nil
	pcall(function() fen = sess.engine:getFen() end)
	local totalPieces = fen and countFenPieces(fen) or 32
	local halfmove = 0
	if type(fen) == "string" then
		local parts = string.split(fen, " ")
		halfmove = tonumber(parts[5]) or 0
	end

	-- 2. Forced Checkmate Alerts
	if myMate and myMate > 0 then
		if myMate == 1 then
			return "hyped", "Skakmat satu langkah — tutup papan, pulang!", BADGE_COLORS.mate
		elseif myMate <= 4 then
			return "hyped", string.format("Skakmat otw dalam %d langkah! Jangan sampai kepeleset.", myMate), BADGE_COLORS.mate
		else
			return "hyped", string.format("Ada jalur skakmat paksa nih (M%d), tinggal kawal bersih.", myMate), BADGE_COLORS.mate
		end
	elseif myMate and myMate < 0 then
		return "panic", string.format("Woi bahaya! Lawan punya skakmat M%d — rapetin pertahanan!", math.abs(myMate)), BADGE_COLORS.turbo
	end

	-- 3. Auto-Farm Controlled-Loss & Guard Callouts
	if CONFIG.AutoFarm and sess.kind == "online" then
		if f.phase == "resigning" or f.resignPending then
			return "mischief", "Pura-pura mikir bentar terus resign rapi — anti-rungkat aman.", BADGE_COLORS.farm
		elseif f.throwArmed and (f.phase == "blunder" or f.phase == "weak") then
			return "mischief", string.format("Akting blunder natural (%d/%d) biar win streak nggak dicurigai.", f.blunderMovesPlayed, f.maxBlunderMoves), BADGE_COLORS.farm
		elseif f.throwArmed and f.phase == "opening" then
			return "mischief", string.format("Opening normal dulu, jadwal kalah aman mulai di langkah #%d.", f.throwStartMove), BADGE_COLORS.farm
		elseif type(f.deferReason) == "string" and string.find(f.deferReason, "Deferred", 1, true) then
			return "smug", "Tahan dulu throw-nya — " .. f.deferReason .. ".", BADGE_COLORS.vpssf
		end
	end

	-- 4. Spectator Turbo Pause & Anti-Engine Turbo / Suspect Alerts
	if CONFIG.AntiEngineTurbo and sess.kind == "online" then
		if o.spectatorPaused and (o.spectators or 0) > 0 then
			return "mischief", string.format("Ada %d penonton — Turbo dipause dulu sampai sepi.", o.spectators), BADGE_COLORS.fallback
		elseif o.engineDetected and o.turboActive then
			return "cool", string.format("Lawan bau engine (%d%%) — kacamata item, Full SF19!", o.suspicion), BADGE_COLORS.turbo
		elseif o.turboActive then
			return "cool", "Jam mulai mepet — mode Turbo ngebut otomatis.", BADGE_COLORS.turbo
		elseif o.suspect then
			return "thinking", string.format("Lawan main tajam banget (%d%%), tempo dinaikin.", o.suspicion), BADGE_COLORS.suspect
		end
	end

	-- 4b. Puzzle Finished / Missed / Auto Next Puzzle
	if sess.kind == "puzzle" and sess.pz then
		if sess.pz.done then
			if CONFIG.AutoNextPuzzle then
				return "hyped", "Puzzle beres! Otomatis lanjut ke puzzle berikutnya...", BADGE_COLORS.puzzle
			end
			return "hyped", "Mantap, puzzle selesai! Klik Next buat lanjut.", BADGE_COLORS.puzzle
		elseif sess.pz.missed or sess.pz.wrong or sess.pz.msg == "wrong" then
			if CONFIG.AutoNextPuzzle then
				return "nervous", "Puzzle gagal — otomatis lanjut ke puzzle berikutnya...", BADGE_COLORS.puzzle
			end
			return "nervous", "Salah langkah — coba lagi atau klik Next.", BADGE_COLORS.puzzle
		end
	end

	-- 5. Tactical Highlights (Blunder, Ponder Hit, Promo, Sharp Only-Move, Auto-Adapt)
	if res then
		if res.evalSwing and res.evalSwing >= 200 and myEval >= 150 then
			return "smug", string.format("Lawan blunder! Hukum pakai %s (+%.1f).", res.san or res.best, myEval / 100), BADGE_COLORS.gm
		end
		if res.prefetched and (res.ms or 0) <= 5 then
			return "smug", "Ponder Hit 0ms! Balasan lawan udah ketebak.", BADGE_COLORS.vpssf
		end
		if res.promoChar then
			return "hyped", string.format("Pion nyampe ujung — langsung promosi =%s!", res.promoChar), BADGE_COLORS.mate
		end
		if res.pvGapCp and res.pvGapCp >= 110 and not res.isCapture then
			return "thinking", string.format("Posisi tajam! Cuma %s yang kuat (+%.1f).", res.san or res.best, res.pvGapCp / 100), BADGE_COLORS.mate
		end
		if res.isAdapted and res.effStyle then
			return "cool", string.format("Lawan alot — engine otomatis naik ke %s.", res.effStyle), BADGE_COLORS.vpssf
		end
	end

	-- 6. Draw / 50-Move / Tight Endgame Warnings
	if halfmove >= 60 then
		return "draw", string.format("Awas aturan 50 langkah (%d/100) — bisa remis.", halfmove), BADGE_COLORS.fallback
	elseif totalPieces <= 4 and math.abs(myEval) <= 35 then
		return "draw", "Bidak sisa dikit dan seri — bau-bau draw kuat.", BADGE_COLORS.fallback
	elseif totalPieces <= 10 and math.abs(myEval) <= 25 then
		return "draw", string.format("Endgame ketat (%d bidak) — adu tempo & presisi.", totalPieces), BADGE_COLORS.fallback
	elseif ply >= 40 and math.abs(myEval) <= 18 then
		return "draw", "Posisi masih buntu & seimbang, peluang draw tinggi.", BADGE_COLORS.fallback
	end

	-- 7. Clock Drama Alerts (Online)
	if sess.kind == "online" and sess.clocks and sess.myColor then
		local myMs = getLiveClockMs(sess, sess.myColor)
		local oppMs = getLiveClockMs(sess, -sess.myColor)
		if myMs and oppMs then
			local mySec = myMs / 1000
			local oppSec = oppMs / 1000
			if oppSec < 15 and mySec > (oppSec + 8) then
				return "smug", string.format("Jam lawan tinggal %.0fd — terus tekan!", oppSec), BADGE_COLORS.gm
			elseif mySec < 20 then
				return "panic", string.format("Jam mepet (%.0fd)! Gerak cepat biar aman.", mySec), BADGE_COLORS.turbo
			elseif (CONFIG.MaxClockLead or 30) > 0 and (mySec - oppSec) > (CONFIG.MaxClockLead or 30) and mySec >= 42 then
				return "calm", string.format("Jam unggul +%dd — santaiin dikit biar natural.", math.floor(mySec - oppSec)), BADGE_COLORS.vpssf
			end
		end
	end

	-- 8. Thinking / Waiting / General Position Commentary
	if thinking then
		return "thinking", "Bentaran, lagi ngintip variasi paling tajam...", BADGE_COLORS.thinking
	end
	if sess.myColor ~= nil and not sess:isMyTurn() then
		if sess.kind == "puzzle" or sess.kind == "rush" then
			return "calm", "Langkah bagus! Tunggu balasan puzzle sebentar...", BADGE_COLORS.puzzle
		end
		local prefetching = (ClientCtx.PrefetchDone ~= nil and not ClientCtx.PrefetchDone.done)
		if prefetching then
			return "thinking", "Sambil lawan mikir, aku siapin balasan 0ms.", BADGE_COLORS.vpssf
		end
		return "calm", "Giliran lawan — kita liat dia berani ke mana.", BADGE_COLORS.idle
	end

	if myEval >= 320 and totalPieces <= 12 then
		return "smug", string.format("Menang telak (+%.1f), konversi endgame bersih!", myEval / 100), BADGE_COLORS.gm
	elseif myEval >= 180 then
		return "smug", string.format("Posisi enak (+%.1f) — jaga tekanan terus.", myEval / 100), BADGE_COLORS.gm
	elseif myEval <= -180 then
		return "panic", string.format("Lagi ketekan (%.1f), cari counterplay!", myEval / 100), BADGE_COLORS.fallback
	elseif fullMove <= (CONFIG.FastOpeningMoves or 5) then
		return "calm", string.format("Opening lancar (#%d), hemat waktu buat tengah.", fullMove), BADGE_COLORS.book
	elseif res and res.gmRank and res.gmRank > 1 then
		return "calm", string.format("Ambil opsi #%d (-%dcp) biar main natural.", res.gmRank, res.gmLossCp or 0), BADGE_COLORS.gm
	end

	return "calm", "Posisi aman terkendali — lanjut sesuai rencana.", BADGE_COLORS.stockfish
end

local function updateEngineBadge(text, kind, sess, res, thinking)
	if not HUD.root then
		return
	end
	sess = sess or (ClientCtx.App and ClientCtx.App.session)
	local col = BADGE_COLORS[kind] or BADGE_COLORS.idle
	if res and res.mate and res.mate ~= 0 then
		col = BADGE_COLORS.mate
	end
	HUD.lastKind = kind or "idle"
	HUD.title.Text = text
	HUD.dot.BackgroundColor3 = col

	-- Clean RoChess-native outline (subtle tint only on Mate / Turbo)
	local isMateAlert = (res and res.mate and res.mate ~= 0)
	if isMateAlert then
		HUD.stroke.Color = Color3.fromRGB(168, 134, 58)
	elseif kind == "turbo" then
		HUD.stroke.Color = Color3.fromRGB(164, 62, 62)
	else
		HUD.stroke.Color = Color3.fromRGB(64, 68, 76)
	end

	-- High-contrast Chess.com / Lichess Eval Pill
	local evCp = (res and res.evalCp) or ClientCtx.EvalWhiteCp or 0
	local evMate = (res and res.mate) or ClientCtx.EvalMate
	local hasGame = (sess ~= nil and sess.kind ~= "idle")
	local evTxt = "--"
	if hasGame then
		if evMate and evMate ~= 0 then
			evTxt = (evMate > 0 and "+M" or "-M") .. tostring(math.abs(evMate))
		else
			local pw = evCp / 100
			if math.abs(pw) < 0.05 then
				evTxt = "0.0"
			elseif math.abs(pw) >= 10 then
				evTxt = string.format("%+.0f", pw)
			else
				evTxt = string.format("%+.1f", pw)
			end
		end
	end
	HUD.evalText.Text = evTxt

	local myColor = (sess and sess.myColor) or 1
	local myM = evMate and (evMate * myColor) or nil
	if not hasGame then
		HUD.evalPill.BackgroundColor3 = Color3.fromRGB(50, 52, 57)
		HUD.evalText.TextColor3 = Color3.fromRGB(178, 182, 190)
		if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(70, 74, 84) end
	elseif myM and myM ~= 0 then
		if myM > 0 then
			HUD.evalPill.BackgroundColor3 = Color3.fromRGB(242, 190, 66)
			HUD.evalText.TextColor3 = Color3.fromRGB(26, 20, 8)
			if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(242, 190, 66) end
		else
			HUD.evalPill.BackgroundColor3 = Color3.fromRGB(202, 52, 49)
			HUD.evalText.TextColor3 = Color3.fromRGB(255, 255, 255)
			if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(224, 86, 82) end
		end
	elseif evCp >= 30 then
		-- White advantage: crisp ivory pill + dark ink
		HUD.evalPill.BackgroundColor3 = Color3.fromRGB(240, 239, 234)
		HUD.evalText.TextColor3 = Color3.fromRGB(22, 24, 30)
		if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(210, 208, 200) end
	elseif evCp <= -30 then
		-- Black advantage: crisp obsidian pill + bright white ink
		HUD.evalPill.BackgroundColor3 = Color3.fromRGB(23, 24, 27)
		HUD.evalText.TextColor3 = Color3.fromRGB(243, 244, 246)
		if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(78, 82, 92) end
	else
		HUD.evalPill.BackgroundColor3 = Color3.fromRGB(54, 57, 64)
		HUD.evalText.TextColor3 = Color3.fromRGB(236, 238, 244)
		if HUD.evalStroke then HUD.evalStroke.Color = Color3.fromRGB(78, 82, 92) end
	end

	-- Update Coach Avatar Mood & Speech
	local mood, msg, fyiCol = computeLiveFyi(sess, res, thinking)
	HUD.say(msg, mood, fyiCol)
end

local function resetOpponentTracker(sess, gameId)
	local o = ClientCtx.Opp
	o.gameRef = sess
	o.gameId = gameId
	o.lastPly = -1
	o.oppTurnStartAt = os.clock()
	o.baseMs = nil
	o.incMs = 0
	o.expectedByPly = {}
	o.checked = 0
	o.hits = 0
	o.streak = 0
	o.maxStreak = 0
	o.fastHits = 0
	o.blunders = 0
	o.blunderPenalty = 0
	o.lastEvalForMe = nil
	o.lastEvalSource = nil
	o.times = {}
	o.suspicion = 0
	o.suspect = false
	o.engineDetected = false
	o.clockPressure = false
	o.turboActive = false
	o.turboReason = nil
	o.spectators = 0
	o.spectatorPaused = false
	o.spectatorNotified = false
	o.notified = false
	o.adaptTier = nil
	o.lastAdaptPly = -1
	ClientCtx.LastMyTurnResult = nil
	cancelPrefetchState()
end

local function recomputeOpponentSuspicion()
	local o = ClientCtx.Opp
	local score = 0
	local rate = (o.checked > 0) and (o.hits / o.checked) or 0

	if o.checked >= 5 then
		score += math.clamp(math.floor((rate - 0.45) * 140), 0, 62)
	elseif o.checked >= 3 then
		-- Early Suspect-tier scoring (cannot trigger confirmed ENGINE until checked >= 5)
		score += math.clamp(math.floor((rate - 0.42) * 115), 0, 48)
	end

	-- Credit best streak (maxStreak) so 4/5 fast hits doesn't fail on mid-sequence permutation
	local effStreak = math.max(o.streak or 0, o.maxStreak or 0)
	if effStreak >= 6 then
		score += 36
	elseif effStreak == 5 then
		score += 26
	elseif effStreak == 4 then
		score += 18
	elseif effStreak == 3 then
		score += 10
	end

	if o.fastHits >= 5 then
		score += 20
	elseif o.fastHits == 4 then
		score += 14
	elseif o.fastHits == 3 then
		score += 8
	end

	-- Robotic cadence & fast-mean signal (requires >= 4 non-trivial timings & >= 65% accuracy)
	if #o.times >= 4 and o.checked >= 3 and rate >= 0.65 then
		local sum = 0
		for _, t in ipairs(o.times) do sum += t end
		local mean = sum / #o.times
		local var = 0
		for _, t in ipairs(o.times) do var += (t - mean) * (t - mean) end
		local std = math.sqrt(var / #o.times)
		if std < 0.38 and mean < 3.4 then
			score += 16
		elseif mean <= 1.25 and std < 0.65 then
			score += 10
		end
	end

	-- Rolling, capped human blunder penalty (decays after consecutive Stockfish hits)
	if (o.blunderPenalty or 0) > 0 then
		score -= math.min(o.blunderPenalty, 56)
	end

	o.suspicion = math.clamp(score, 0, 100)

	-- Confirmed ENGINE hysteresis latch: requires >= 5 non-trivial moves and >= 72%
	if o.checked >= 5 and o.suspicion >= 72 then
		o.engineDetected = true
	elseif o.engineDetected and o.suspicion < 45 then
		o.engineDetected = false
		o.notified = false
	end

	-- Early SUSPECT tier: checked >= 3 with 3/3 fast hits OR suspicion >= 52 (hysteresis release < 35)
	if o.engineDetected or (o.checked >= 3 and ((o.hits == o.checked and o.fastHits >= 3) or o.suspicion >= 52)) then
		o.suspect = true
	elseif o.suspect and o.suspicion < 35 then
		o.suspect = false
	end
end

local function getLiveSpectatorCount(sess)
	if not sess or sess.kind ~= "online" or sess.over then
		return 0
	end
	local n = tonumber(sess.watchers) or 0
	return (n > 0) and math.floor(n) or 0
end

local function formatOpponentLabel(sess)
	if not sess or sess.kind ~= "online" then
		return "Opponent: --"
	end
	local o = ClientCtx.Opp
	local specSuffix = ((o.spectators or 0) > 0) and string.format(" · %d spec", o.spectators) or ""
	if o.spectatorPaused then
		return string.format("Opponent: %s (%d%%) · TURBO PAUSED%s", o.engineDetected and "ENGINE" or "Pressure", o.suspicion, specSuffix)
	elseif o.engineDetected then
		return string.format("Opponent: ENGINE (%d%% · %d/%d) · TURBO%s", o.suspicion, o.hits, o.checked, specSuffix)
	elseif o.turboActive then
		return string.format("Opponent: %s%d%% · TURBO (%s)%s", o.suspect and "SUSPECT " or "", o.suspicion, o.turboReason or "Clock", specSuffix)
	elseif o.suspect then
		return string.format("Opponent: SUSPECT (%d%% · %d/%d match)%s", o.suspicion, o.hits, o.checked, specSuffix)
	elseif o.checked > 0 then
		return string.format("Opponent: Human (%d%% · %d/%d match)%s", o.suspicion, o.hits, o.checked, specSuffix)
	end
	return "Opponent: Scanning..." .. specSuffix
end

local function updateOpponentDetector(sess)
	if not sess or sess.kind ~= "online" or not sess.engine then
		if ClientCtx.Opp.gameId ~= nil or ClientCtx.Opp.gameRef ~= nil then
			resetOpponentTracker(nil, nil)
		end
		return
	end

	local gid = tostring(sess.id or "online")
	local o = ClientCtx.Opp
	-- v2.1.0 Fix #2: track both table ref and id so nil/reused sess.id never leaks prior game ClientCtx
	if o.gameRef ~= sess or o.gameId ~= gid then
		resetOpponentTracker(sess, gid)
	end

	-- Capture TC baseMs at ply <= 1 (or infer from sess.tc)
	if o.baseMs == nil then
		local bMs, iMs = resolveSessionTimeControl(sess)
		if bMs then
			o.baseMs = bMs
			o.incMs = iMs or 0
		end
	end

	local ply = getSessionPly(sess)
	local now = os.clock()

	if ply ~= o.lastPly then
		local prevPly = o.lastPly
		o.lastPly = ply

		if not sess.over then
			if not sess:isMyTurn() then
				-- We just played our move; start opponent timer & prefetch their expected Stockfish ponder reply!
				o.oppTurnStartAt = now
				local myUci = (type(sess.ucis) == "table") and sess.ucis[ply] or nil
				local lastRes = ClientCtx.LastMyTurnResult
				if lastRes
					and isStockfishSource(lastRes.source)
					and lastRes.best == myUci
					and type(lastRes.ponder) == "string"
					and #lastRes.ponder >= 4
				then
					local oppFen = sess.engine:getFen()
					o.expectedByPly[ply + 1] = {
						uci = lastRes.ponder,
						myUci = myUci,
						myCapture = lastRes.isCapture == true,
						myToSq = string.sub(myUci, 3, 4),
						oppFen = oppFen,
						source = lastRes.source,
					}
					launchPonderPrefetch(oppFen, lastRes.ponder, sess)
				else
					-- Clear any stale pre-seeded entry if user played a different move or source was Luau/Book
					o.expectedByPly[ply + 1] = nil
				end
			else
				-- Opponent just moved (it is our turn again!)
				-- Cancel non-matching speculative prefetch immediately so live solvePosition has zero lock contention
				local curF4 = fen4Key(sess.engine:getFen())
				if ClientCtx.PrefetchFen4 ~= "" and ClientCtx.PrefetchFen4 ~= curF4 then
					cancelPrefetchState()
				end

				-- Score opponent move on both normal +1 ply transitions AND instant <0.13s premove +2 ply jumps!
				if prevPly >= 0 and (ply == prevPly + 1 or ply == prevPly + 2) then
					local jumpedTwo = (ply == prevPly + 2)
					local oppUci = (type(sess.ucis) == "table") and sess.ucis[ply] or nil
					local exp = o.expectedByPly[ply]
					local validExp = (type(exp) == "table") and isStockfishSource(exp.source)
					if validExp and jumpedTwo then
						local myPlayed = (type(sess.ucis) == "table") and sess.ucis[ply - 1] or nil
						if exp.myUci ~= nil and myPlayed ~= exp.myUci then
							validExp = false
						end
					end

					local dt
					if jumpedTwo then
						if ClientCtx.LastAutoClickAt > 0 and (now - ClientCtx.LastAutoClickAt) <= 1.5 then
							dt = math.clamp(now - ClientCtx.LastAutoClickAt, 0.05, 1.5)
						else
							dt = 0.08
						end
					else
						dt = now - (o.oppTurnStartAt > 0 and o.oppTurnStartAt or now)
					end

					local isTrivial = false
					if validExp then
						local oppTo = (type(oppUci) == "string" and #oppUci >= 4) and string.sub(oppUci, 3, 4) or ""
						-- 1. Immediate recapture on the square we just captured on
						if exp.myCapture and oppTo == exp.myToSq then
							isTrivial = true
						end
						-- 2. Forced move / check evasion with <= 2 legal moves
						if not isTrivial and type(exp.oppFen) == "string" then
							pcall(function()
								local b = PureChess.new(exp.oppFen)
								if #b:legalMoves() <= 2 then
									isTrivial = true
								end
							end)
						end
					end

					-- Start detection at ply >= 9 (Move 5+) on non-trivial moves
					if ply >= 9 and not isTrivial and dt >= 0.04 and dt <= 120 then
						table.insert(o.times, dt)
						if #o.times > 20 then
							table.remove(o.times, 1)
						end
					end

					if ply >= 9 and validExp and exp.uci and not isTrivial then
						o.checked += 1
						if oppUci == exp.uci then
							o.hits += 1
							o.streak += 1
							if o.streak > o.maxStreak then o.maxStreak = o.streak end
							if dt <= 2.2 then
								o.fastHits += 1
							end
							-- Rolling decay of blunder penalty on verified top-move hits
							if (o.blunderPenalty or 0) > 0 then
								o.blunderPenalty = math.max(0, o.blunderPenalty - 10)
							end
						else
							o.streak = 0
						end
					end

					recomputeOpponentSuspicion()
				end
			end
		end
	end

	-- TC-relative clockPressure WITH release hysteresis (prevents +1/+2s increment sawtooth flickering)
	local clockPressure = o.clockPressure == true
	if sess.over then
		clockPressure = false
	elseif sess.clocks and sess.myColor then
		local myMs = getLiveClockMs(sess, sess.myColor)
		local oppMs = getLiveClockMs(sess, -sess.myColor)
		if myMs and oppMs then
			local baseMs = o.baseMs or 180000
			local defTrigger = math.clamp(baseMs * 0.14, 8000, 20000)
			local defRelease = defTrigger * 0.65
			local deficit = oppMs - myMs

			local shouldEngage = (myMs < 14000)
				or (myMs < 26000 and oppMs > (myMs - 4000))
				or (deficit >= defTrigger and myMs < (baseMs * 0.85))

			if shouldEngage then
				clockPressure = true
			elseif clockPressure then
				local canRelease = (myMs >= 18000)
					and not (myMs < 30000 and oppMs > (myMs - 2000))
					and (deficit < defRelease or myMs >= (baseMs * 0.90))
				if canRelease then
					clockPressure = false
				end
			end
		end
	end
	o.clockPressure = clockPressure

	local farmSuppress = (CONFIG.AutoFarm and ClientCtx.Farm.throwArmed == true)
	local spectators = getLiveSpectatorCount(sess)
	local rawWantTurbo = (not farmSuppress) and CONFIG.AntiEngineTurbo and (o.engineDetected or clockPressure)
	local specSuppress = CONFIG.PauseTurboOnSpectate and (spectators > 0)
	local wantTurbo = rawWantTurbo and (not specSuppress)

	o.spectators = spectators
	o.spectatorPaused = specSuppress and rawWantTurbo
	o.turboActive = wantTurbo
	o.turboReason = wantTurbo and (o.engineDetected and "Engine" or (clockPressure and "Clock" or nil)) or nil

	if o.spectatorPaused and not o.spectatorNotified then
		o.spectatorNotified = true
		pcall(function()
			Library:Notify({
				Title = "Turbo Paused (Spectator)",
				Description = string.format("Ada %d penonton — Turbo ditahan otomatis sampai nggak ada yang spectate.", spectators),
				Time = 4.0,
			})
		end)
	elseif spectators == 0 and o.spectatorNotified then
		o.spectatorNotified = false
		if wantTurbo then
			pcall(function()
				Library:Notify({
					Title = "Turbo Resumed",
					Description = "Semua penonton sudah keluar — Turbo Mode aktif kembali.",
					Time = 3.5,
				})
			end)
		end
	end

	if o.engineDetected and not o.notified and CONFIG.AntiEngineTurbo and not farmSuppress then
		o.notified = true
		pcall(function()
			Library:Notify({
				Title = "Engine Opponent Detected",
				Description = o.spectatorPaused
					and string.format("Suspicion %d%% (%d/%d). Turbo ditahan sementara karena ada %d penonton.", o.suspicion, o.hits, o.checked, spectators)
					or string.format("Suspicion %d%% (%d/%d non-trivial top moves). Full SF19 + Turbo engaged.", o.suspicion, o.hits, o.checked),
				Time = 4.5,
			})
		end)
	end

	setUiLabel("OpponentLabel", formatOpponentLabel(sess))
end

-- ============================================================================
-- 7B. AUTO-FARM ELO ENGINE (PERSISTENT ACROSS TELEPORTS + ANTI-RUNGKAT GUARD)
-- ============================================================================
do
	local FARM_DIR_ROOT = "BeverlyHub"
	local FARM_DIR = "BeverlyHub/RoChess"
	local FARM_FILE = "BeverlyHub/RoChess/farm_state.json"

	local function rollJitteredTarget(base)
		local b = math.clamp(math.floor(tonumber(base) or 45), 20, 150)
		return math.max(12, math.floor(b * (0.80 + math.random() * 0.40) + 0.5))
	end

	local function ensureRootData()
		if type(ClientCtx.Farm.data) ~= "table" then
			ClientCtx.Farm.data = { version = 1, resume = {}, buckets = {} }
		end
		if type(ClientCtx.Farm.data.buckets) ~= "table" then
			ClientCtx.Farm.data.buckets = {}
		end
		if type(ClientCtx.Farm.data.resume) ~= "table" then
			ClientCtx.Farm.data.resume = {}
		end
		return ClientCtx.Farm.data
	end

	function Farm.loadState()
		ensureRootData()
		if type(isfile) ~= "function" or type(readfile) ~= "function" then
			return
		end
		local okF, exists = pcall(isfile, FARM_FILE)
		if not okF or not exists then
			return
		end
		local okR, raw = pcall(readfile, FARM_FILE)
		if not okR or type(raw) ~= "string" or #raw < 2 then
			return
		end
		local okD, parsed = pcall(HttpService.JSONDecode, HttpService, raw)
		if okD and type(parsed) == "table" then
			if type(parsed.buckets) ~= "table" then parsed.buckets = {} end
			if type(parsed.resume) ~= "table" then parsed.resume = {} end
			ClientCtx.Farm.data = parsed
		end
	end

	function Farm.saveState(includeResume)
		local root = ensureRootData()
		if includeResume then
			if CONFIG.AutoFarm then
				root.resume = {
					active = true,
					untilTs = os.time() + 120,
					autoPlay = CONFIG.AutoPlay,
					autoFind = CONFIG.AutoFindMatch,
					autoFindTc = CONFIG.AutoFindTc,
					lossMode = CONFIG.FarmLossMode,
					lossAfter = CONFIG.FarmLossAfterElo,
					stopAt = CONFIG.FarmStopAtElo,
					breather = CONFIG.FarmHumanBreather,
					keepPos = CONFIG.FarmKeepPositive,
				}
			else
				root.resume = { active = false }
			end
		end
		if type(writefile) ~= "function" then
			return
		end
		pcall(function()
			if type(makefolder) == "function" then
				if type(isfolder) ~= "function" or not isfolder(FARM_DIR_ROOT) then
					pcall(makefolder, FARM_DIR_ROOT)
				end
				if type(isfolder) ~= "function" or not isfolder(FARM_DIR) then
					pcall(makefolder, FARM_DIR)
				end
			end
			local encoded = HttpService:JSONEncode(root)
			writefile(FARM_FILE, encoded)
		end)
	end

	function Farm.clearResume()
		local root = ensureRootData()
		root.resume = { active = false }
		Farm.saveState(false)
	end

	function Farm.applyTeleportResume()
		local root = ensureRootData()
		local r = root.resume
		if type(r) ~= "table" or not r.active then
			return
		end
		local untilTs = tonumber(r.untilTs) or 0
		root.resume = { active = false }
		Farm.saveState(false)
		if os.time() > untilTs then
			return
		end
		pcall(function()
			if Options.FarmLossMode and type(r.lossMode) == "string" then Options.FarmLossMode:SetValue(r.lossMode) end
			if Options.FarmLossAfterElo and tonumber(r.lossAfter) then Options.FarmLossAfterElo:SetValue(r.lossAfter) end
			if Options.FarmStopAtElo and tonumber(r.stopAt) then Options.FarmStopAtElo:SetValue(r.stopAt) end
			if Toggles.FarmHumanBreather and type(r.breather) == "boolean" then Toggles.FarmHumanBreather:SetValue(r.breather) end
			if Toggles.FarmKeepPositive and type(r.keepPos) == "boolean" then Toggles.FarmKeepPositive:SetValue(r.keepPos) end
			if Options.AutoFindTc and type(r.autoFindTc) == "string" then Options.AutoFindTc:SetValue(r.autoFindTc) end
			if Toggles.AutoPlay and r.autoPlay ~= false then Toggles.AutoPlay:SetValue(true) end
			if Toggles.AutoFindMatch and r.autoFind ~= false then Toggles.AutoFindMatch:SetValue(true) end
			if Toggles.AutoFarm then Toggles.AutoFarm:SetValue(true) end
			syncConfigFromUI()
		end)
	end

	local function classFromTcString(tc)
		if type(tc) ~= "string" then
			return nil
		end
		local mStr, iStr = string.match(tc, "(%d+%.?%d*)%+(%d+%.?%d*)")
		if not mStr then
			return nil
		end
		local estSec = (tonumber(mStr) or 0) * 60 + 40 * (tonumber(iStr) or 0)
		if estSec < 180 then return "bullet" end
		if estSec < 600 then return "blitz" end
		return "rapid"
	end

	function Farm.getSessionClass(app, sess)
		if sess then
			local c = sess.class or sess.tcClass or sess.category
			if type(c) == "string" and (c == "bullet" or c == "blitz" or c == "rapid") then
				return c
			end
			local bMs, iMs = resolveSessionTimeControl(sess)
			if bMs then
				local estSec = (bMs / 1000) + 40 * ((iMs or 0) / 1000)
				if estSec < 180 then return "bullet" end
				if estSec < 600 then return "blitz" end
				return "rapid"
			end
		end
		local chosenTc = (CONFIG.AutoFindTc ~= "Selected") and CONFIG.AutoFindTc or (app and app.selectedTc)
		return classFromTcString(chosenTc) or ClientCtx.Farm.activeClass or "blitz"
	end

	function Farm.getBucket(className)
		local root = ensureRootData()
		local uid = tostring(LocalPlayer and LocalPlayer.UserId or 0)
		local cls = className or ClientCtx.Farm.activeClass or "blitz"
		local key = uid .. ":" .. cls
		local b = root.buckets[key]
		if type(b) ~= "table" then
			b = {
				startRating = nil,
				lastKnownRating = nil,
				eloGainedSinceLoss = 0,
				nextLossTargetElo = rollJitteredTarget(CONFIG.FarmLossAfterElo),
				wins = 0,
				losses = 0,
				draws = 0,
				controlledLosses = 0,
				gamesSinceBreak = 0,
				nextBreakAfter = math.random(5, 8),
				netElo = 0,
				obsK = 24,
				lastGameId = "",
			}
			root.buckets[key] = b
		else
			if not tonumber(b.nextLossTargetElo) or b.nextLossTargetElo < 12 then
				b.nextLossTargetElo = rollJitteredTarget(CONFIG.FarmLossAfterElo)
			end
			if not tonumber(b.nextBreakAfter) or b.nextBreakAfter < 3 then
				b.nextBreakAfter = math.random(5, 8)
			end
			b.eloGainedSinceLoss = tonumber(b.eloGainedSinceLoss) or 0
			b.wins = tonumber(b.wins) or 0
			b.losses = tonumber(b.losses) or 0
			b.draws = tonumber(b.draws) or 0
			b.controlledLosses = tonumber(b.controlledLosses) or 0
			b.gamesSinceBreak = tonumber(b.gamesSinceBreak) or 0
			b.netElo = tonumber(b.netElo) or 0
			b.obsK = tonumber(b.obsK) or 24
			b.lastGameId = tostring(b.lastGameId or "")
		end
		return b
	end

	function Farm.isTournamentMatch(app, sess)
		if app and app.Tournament and type(app.Tournament.isEntrant) == "function" then
			local okT, isInTour = pcall(app.Tournament.isEntrant)
			if okT and isInTour then
				return true
			end
		end
		if sess and (sess.tourId ~= nil or sess.tournament ~= nil or sess.isTournament == true) then
			return true
		end
		return false
	end

	function Farm.isRatedOnline(app, sess)
		if not sess or sess.kind ~= "online" then
			return false
		end
		if Farm.isTournamentMatch(app, sess) then
			return false
		end
		if sess.rated == false or sess.isRated == false or sess.casual == true or sess.friendly == true then
			return false
		end
		return true
	end

	function Farm.getProfileRating(app, className)
		if app and type(app.profile) == "table" and type(app.profile.ratings) == "table" then
			local entry = app.profile.ratings[className]
			if type(entry) == "table" and tonumber(entry.r) then
				return math.floor(tonumber(entry.r) + 0.5), (entry.prov == true)
			end
		end
		return nil, false
	end

	function Farm.getSessionRatings(app, sess, className)
		local myR, oppR, oppUid, prov = nil, nil, nil, false
		if sess and sess.myColor then
			local mySlot = (sess.myColor == 1) and sess.white or sess.black
			local oppSlot = (sess.myColor == 1) and sess.black or sess.white
			if type(mySlot) == "table" then
				myR = tonumber(mySlot.rating)
				if mySlot.prov == true then prov = true end
			end
			if type(oppSlot) == "table" then
				oppR = tonumber(oppSlot.rating)
				oppUid = tonumber(oppSlot.userId or oppSlot.id)
			end
		end
		local profR, profProv = Farm.getProfileRating(app, className)
		if not myR then myR = profR end
		if profProv then prov = true end
		return myR, oppR, oppUid, prov
	end

	function Farm.estimateExpectedLoss(myRating, oppRating, bucket, isProv)
		local eMe = 1 / (1 + (10 ^ ((oppRating - myRating) / 400)))
		local baseK = math.clamp(tonumber(bucket and bucket.obsK) or 24, 16, 48)
		local kCons = isProv and math.max(40, baseK * 1.25) or math.max(24, baseK * 1.15)
		return math.ceil(kCons * eMe) + 2, eMe
	end

	function Farm.onLossTargetChanged()
		local b = Farm.getBucket(ClientCtx.Farm.activeClass)
		local base = CONFIG.FarmLossAfterElo or 45
		local lo = math.max(12, math.floor(base * 0.80))
		local hi = math.max(lo + 2, math.ceil(base * 1.20))
		if b.nextLossTargetElo < lo or b.nextLossTargetElo > hi then
			b.nextLossTargetElo = rollJitteredTarget(base)
			Farm.saveState(false)
		end
	end

	function Farm.disarmThrow(reason)
		local f = ClientCtx.Farm
		local wasArmed = f.throwArmed or f.resignPending or f.phase ~= "idle"
		f.throwArmed = false
		f.phase = "idle"
		f.resignGen += 1
		f.resignPending = false
		f.blunderMovesPlayed = 0
		f.lastBlunderPly = -1
		if reason then
			f.deferReason = reason
		end
		if wasArmed then
			ClientCtx.LastAutoKey = ""
			ClientCtx.AutoRetryAfter = 0
			scheduleRecalc()
		end
		Farm.refreshUi(ClientCtx.App, ClientCtx.App and ClientCtx.App.session)
	end

	function Farm.resetStats()
		local cls = Farm.getSessionClass(ClientCtx.App, ClientCtx.App and ClientCtx.App.session)
		local b = Farm.getBucket(cls)
		local curR = Farm.getProfileRating(ClientCtx.App, cls) or b.lastKnownRating
		b.startRating = curR
		b.lastKnownRating = curR
		b.eloGainedSinceLoss = 0
		b.nextLossTargetElo = rollJitteredTarget(CONFIG.FarmLossAfterElo)
		b.wins = 0
		b.losses = 0
		b.draws = 0
		b.controlledLosses = 0
		b.gamesSinceBreak = 0
		b.nextBreakAfter = math.random(5, 8)
		b.netElo = 0
		b.lastGameId = ""
		ClientCtx.Farm.breakUntil = 0
		ClientCtx.Farm.deferReason = "Stats reset"
		Farm.disarmThrow("Stats reset")
		Farm.saveState(false)
		pcall(function()
			Library:Notify({ Title = "Farm Stats Reset", Description = "Cleared " .. cls .. " Elo cycle & record.", Time = 2.5 })
		end)
	end

	function Farm.shouldUseThrowMove(session)
		if not CONFIG.AutoFarm or not ClientCtx.Farm.throwArmed then
			return false
		end
		if not session or session.kind ~= "online" or session.over or not session:isMyTurn() then
			return false
		end
		return ClientCtx.Farm.phase == "blunder" or ClientCtx.Farm.phase == "weak"
	end

	function Farm.pickThrowMove(fen, session, isCancelled)
		local f = ClientCtx.Farm
		if f.phase == "weak" then
			if math.random() < 0.55 then
				local r = PureChess.pickHumanBlunder(fen, 90, 320, { allowMateIn1 = false })
				if r then
					r.engineLabel = string.format("Farm · Weak (-%dcp)", r.blunderDropCp or 0)
					return enrichMoveInfo(fen, r)
				end
			else
				local r = PureChess.search(fen, 2, 0.08, isCancelled)
				if r then
					r.source = "FarmBlunder"
					r.engineLabel = "Farm · Weak (d2)"
					r.engineKind = "farm"
					return enrichMoveInfo(fen, r)
				end
			end
		end
		local allowM1 = (f.blunderMovesPlayed >= 4)
		local r = PureChess.pickHumanBlunder(fen, 250, 650, { allowMateIn1 = allowM1 })
		return r and enrichMoveInfo(fen, r) or nil
	end

	local function executeCleanResign(app, sess)
		if not ClientCtx.Alive or not CONFIG.AutoFarm or not ClientCtx.Farm.throwArmed then
			return false
		end
		if not app or app.session ~= sess or sess.over then
			return true
		end
		if getSessionPly(sess) < 14 then
			return false
		end
		if not ClientCtx.WindowFocused then
			return false
		end
		if type(app.resign) ~= "function" then
			return false
		end
		local hadSettings = type(app.settings) == "table"
		local prevConfirm = hadSettings and app.settings.confirmResign
		if hadSettings then
			app.settings.confirmResign = false
		end
		local okR = pcall(app.resign)
		if hadSettings then
			app.settings.confirmResign = prevConfirm
		end
		return okR == true
	end

	local function scheduleNaturalResign(app, sess)
		local f = ClientCtx.Farm
		if f.resignPending or not f.throwArmed or sess.over then
			return
		end
		f.phase = "resigning"
		f.resignPending = true
		f.resignGen += 1
		local myGen = f.resignGen

		-- Cancel any in-flight AutoPlay click wait so we resign instead of moving
		ClientCtx.AutoGen += 1
		ClientCtx.AutoPending = false

		task.spawn(function()
			local pauseSec = (CONFIG.FarmLossMode == "LateResign") and randTriangular(3.0, 7.0) or randTriangular(2.5, 6.0)
			setPulseStatus("Farm · Resigning", string.format("Natural pause · %.1fs", pauseSec))
			updateEngineBadge("Farm · Resigning...", "farm")

			local endAt = os.clock() + pauseSec
			while os.clock() < endAt do
				if not ClientCtx.Alive or not CONFIG.AutoFarm or not f.throwArmed or f.resignGen ~= myGen or not app or app.session ~= sess or sess.over then
					if f.resignGen == myGen then
						f.resignPending = false
					end
					return
				end
				task.wait(0.05)
			end

			-- Wait gently if user momentarily alt-tabbed so we don't fire while unfocused
			local focusWaitUntil = os.clock() + 8.0
			while not ClientCtx.WindowFocused and os.clock() < focusWaitUntil do
				if not ClientCtx.Alive or not CONFIG.AutoFarm or not f.throwArmed or f.resignGen ~= myGen or app.session ~= sess or sess.over then
					if f.resignGen == myGen then f.resignPending = false end
					return
				end
				task.wait(0.10)
			end

			for attempt = 1, 2 do
				if not ClientCtx.Alive or not CONFIG.AutoFarm or not f.throwArmed or f.resignGen ~= myGen or app.session ~= sess or sess.over then
					break
				end
				executeCleanResign(app, sess)
				local waitOver = os.clock() + 1.8
				while os.clock() < waitOver and not sess.over and app.session == sess and f.resignGen == myGen do
					task.wait(0.08)
				end
				if sess.over or attempt == 2 then
					break
				end
			end

			if f.resignGen == myGen then
				f.resignPending = false
				if not sess.over and f.throwArmed then
					-- Fallback back to blunder phase if resign didn't land
					f.phase = "blunder"
					scheduleRecalc()
				end
			end
		end)
	end

	function Farm.onSessionStart(app, sess)
		local f = ClientCtx.Farm
		f.gameRef = sess
		f.gameId = tostring(sess.id or "")
		f.gameAccounted = false
		f.settlingGame = false
		f.throwArmed = false
		f.phase = "idle"
		f.blunderMovesPlayed = 0
		f.lastBlunderPly = -1
		f.resignGen += 1
		f.resignPending = false
		f.deferReason = nil

		local cls = Farm.getSessionClass(app, sess)
		f.activeClass = cls
		local b = Farm.getBucket(cls)
		local myR, oppR, oppUid, prov = Farm.getSessionRatings(app, sess, cls)
		f.preMyRating = myR
		f.preOppRating = oppR
		f.preProv = prov
		if myR then
			if not b.startRating then b.startRating = myR end
			b.lastKnownRating = myR
			b.netElo = b.lastKnownRating - b.startRating
			Farm.saveState(false)
		end

		-- Evaluate all 7 Anti-Rungkat Arming Guards once at rated match start (ply <= 1)
		local ply = getSessionPly(sess)
		if ply > 1 then
			return
		end
		if not CONFIG.AutoFarm or not CONFIG.AutoPlay then
			return
		end
		if not Farm.isRatedOnline(app, sess) then
			f.deferReason = Farm.isTournamentMatch(app, sess) and "Tournament (protected)" or "Unrated match"
			return
		end
		if oppUid ~= nil and oppUid <= 0 then
			f.deferReason = "Fallback bot (skipped)"
			return
		end
		if b.eloGainedSinceLoss < b.nextLossTargetElo then
			return
		end

		-- Guard 4: Near Target Elo Cap
		if (CONFIG.FarmStopAtElo or 0) > 0 and myR and myR >= (CONFIG.FarmStopAtElo - 15) then
			f.deferReason = "Near Stop Target Elo (finishing)"
			return
		end

		-- Guard 5: Known & Comparable Opponent
		if not myR or not oppR or myR <= 0 or oppR <= 0 then
			f.deferReason = "Deferred: unknown ratings"
			return
		end
		if oppR < (myR - 120) then
			f.deferReason = string.format("Deferred: Opp -%d Elo (anti-rungkat)", math.floor(myR - oppR))
			return
		end

		-- Guards 6 & 7: Expected Loss Cap & Net Keep Floor (Anti-Rungkat Guarantee!)
		local estLoss = Farm.estimateExpectedLoss(myR, oppR, b, prov)
		if CONFIG.FarmKeepPositive then
			local maxAllowedLoss = math.max(10, math.floor(b.eloGainedSinceLoss * 0.40))
			if estLoss > maxAllowedLoss then
				f.deferReason = string.format("Deferred: Est -%d > 40%% cycle (+%d)", estLoss, b.eloGainedSinceLoss)
				return
			end
			local minKeepFloor = math.max(10, math.floor((CONFIG.FarmLossAfterElo or 45) * 0.25))
			if (b.netElo - estLoss) < minKeepFloor then
				f.deferReason = string.format("Deferred: Net +%d - %d < floor +%d", b.netElo, estLoss, minKeepFloor)
				return
			end
		end

		-- All 7 guards passed -> arm controlled loss naturally!
		f.throwArmed = true
		f.phase = "opening"
		local mode = CONFIG.FarmLossMode or "BlunderResign"
		if mode == "PlayWeak" then
			f.throwStartMove = math.random(4, 7)
			f.maxBlunderMoves = 99
			f.resignMinMove = 20
		elseif mode == "LateResign" then
			f.throwStartMove = math.random(16, 24)
			f.maxBlunderMoves = math.random(1, 2)
			f.resignMinMove = f.throwStartMove + 1
		else -- BlunderResign
			f.throwStartMove = math.random(8, 15)
			f.maxBlunderMoves = math.random(4, 8)
			f.resignMinMove = math.max(14, f.throwStartMove + 2)
		end
		f.deferReason = string.format("Armed (%s @ mv %d · est -%d)", mode, f.throwStartMove, estLoss)
		pcall(function()
			Library:Notify({
				Title = "Controlled Loss Armed",
				Description = string.format("Cycle +%d/%d Elo · %s from move %d (est -%d Elo).", b.eloGainedSinceLoss, b.nextLossTargetElo, mode, f.throwStartMove, estLoss),
				Time = 4.0,
			})
		end)
	end

	function Farm.onSessionOver(app, sess)
		local f = ClientCtx.Farm
		if f.gameAccounted then
			return
		end
		f.gameAccounted = true
		f.resignGen += 1
		f.resignPending = false
		local wasControlled = f.throwArmed == true
		f.throwArmed = false
		f.phase = "idle"

		if not Farm.isRatedOnline(app, sess) then
			Farm.refreshUi(app, sess)
			return
		end

		local ply = getSessionPly(sess)
		local resStr = tostring(sess.result or "")
		local reasonStr = string.lower(tostring(sess.reason or ""))
		if resStr == "*" or ply < 2 or sess.aborted == true or reasonStr == "abort" or reasonStr == "aborted" then
			f.deferReason = "Aborted match (ignored)"
			Farm.refreshUi(app, sess)
			return
		end

		local cls = f.activeClass or Farm.getSessionClass(app, sess)
		local b = Farm.getBucket(cls)
		local curGid = tostring(sess.id or "")
		if curGid ~= "" and b.lastGameId == curGid then
			Farm.refreshUi(app, sess)
			return
		end

		f.settlingGame = true
		local preMyR = f.preMyRating or b.lastKnownRating
		local preOppR = f.preOppRating
		local preProv = f.preProv

		task.spawn(function()
			-- Poll up to 1.8s for server rating update to land on session slot / app.profile before queueing next match
			local postMyR = nil
			local dl = os.clock() + 1.8
			while ClientCtx.Alive and os.clock() < dl do
				local slotR = Farm.getSessionRatings(app, sess, cls)
				local profR = Farm.getProfileRating(app, cls)
				if preMyR and slotR and slotR ~= preMyR then
					postMyR = slotR
					break
				end
				if preMyR and profR and profR ~= preMyR then
					postMyR = profR
					break
				end
				task.wait(0.15)
			end
			if not postMyR then
				local slotR = Farm.getSessionRatings(app, sess, cls)
				postMyR = slotR or Farm.getProfileRating(app, cls) or preMyR
			end

			local myWin = (sess.myColor == 1 and resStr == "1-0") or (sess.myColor == -1 and resStr == "0-1")
			local myLoss = (sess.myColor == 1 and resStr == "0-1") or (sess.myColor == -1 and resStr == "1-0")
			local myDraw = (resStr == "1/2-1/2")
			local delta = (preMyR and postMyR) and (postMyR - preMyR) or 0

			-- Update adaptive observed K-factor via EWMA when delta is non-zero
			if preMyR and preOppR and delta ~= 0 then
				local eMe = 1 / (1 + (10 ^ ((preOppR - preMyR) / 400)))
				local actualS = myWin and 1 or (myDraw and 0.5 or 0)
				local denom = math.abs(actualS - eMe)
				if denom >= 0.12 then
					local impliedK = math.clamp(math.abs(delta) / denom, 12, 64)
					b.obsK = math.floor(((b.obsK or 32) * 0.70 + impliedK * 0.30) * 10 + 0.5) / 10
				end
			end

			if postMyR then
				if not b.startRating then b.startRating = preMyR or postMyR end
				b.lastKnownRating = postMyR
				b.netElo = b.lastKnownRating - b.startRating
			else
				b.netElo = (b.netElo or 0) + delta
			end

			if myWin then
				b.wins += 1
				b.eloGainedSinceLoss += math.max(0, delta)
				f.deferReason = string.format("Won (%+d Elo)", delta)
			elseif myLoss then
				b.losses += 1
				if wasControlled then
					b.controlledLosses += 1
					f.deferReason = string.format("Controlled Loss (%+d Elo · cycle reset)", delta)
				else
					f.deferReason = string.format("Natural Loss (%+d Elo · cycle reset)", delta)
				end
				b.eloGainedSinceLoss = 0
				b.nextLossTargetElo = rollJitteredTarget(CONFIG.FarmLossAfterElo)
			elseif myDraw then
				b.draws += 1
				b.eloGainedSinceLoss = math.max(0, b.eloGainedSinceLoss + delta)
				f.deferReason = string.format("Draw (%+d Elo)", delta)
			end

			if curGid ~= "" then
				b.lastGameId = curGid
			end
			b.gamesSinceBreak += 1

			-- Periodic Human Breather (20-45s every 5-8 games)
			if CONFIG.AutoFarm and CONFIG.FarmHumanBreather and b.gamesSinceBreak >= b.nextBreakAfter then
				local breakSec = randTriangular(20.0, 45.0)
				f.breakUntil = os.clock() + breakSec
				b.gamesSinceBreak = 0
				b.nextBreakAfter = math.random(5, 8)
				f.deferReason = string.format("Breather (%.0fs pause)", breakSec)
			end

			-- Check Stop At Target Elo Cap
			if CONFIG.AutoFarm and (CONFIG.FarmStopAtElo or 0) > 0 and b.lastKnownRating and b.lastKnownRating >= CONFIG.FarmStopAtElo then
				f.deferReason = string.format("Target %d Elo Reached!", CONFIG.FarmStopAtElo)
				if Toggles.AutoFarm then Toggles.AutoFarm:SetValue(false) end
				if ClientCtx.Farm.autoEnabledAutoFind and Toggles.AutoFindMatch then
					Toggles.AutoFindMatch:SetValue(false)
					ClientCtx.Farm.autoEnabledAutoFind = false
				end
				pcall(function()
					Library:Notify({
						Title = "Target Elo Reached!",
						Description = string.format("Reached %d Elo (%+d net). Auto-Farm stopped.", b.lastKnownRating, b.netElo),
						Time = 6.0,
					})
				end)
			end

			-- Roll fresh inter-game queue wait (3-9s for Auto-Farm, 2.4-4.2s for standalone AutoFind)
			f.nextQueueDelay = CONFIG.AutoFarm and randTriangular(3.0, 9.0) or randTriangular(2.4, 4.2)
			Farm.saveState(false)
			f.settlingGame = false
			Farm.refreshUi(app, sess)
		end)
	end

	function Farm.refreshUi(app, sess)
		local f = ClientCtx.Farm
		local cls = Farm.getSessionClass(app, sess)
		f.activeClass = cls
		local b = Farm.getBucket(cls)
		local curR = Farm.getProfileRating(app, cls) or b.lastKnownRating
		if curR and not b.startRating then
			b.startRating = curR
			b.lastKnownRating = curR
		end
		local clsCap = string.upper(string.sub(cls, 1, 1)) .. string.sub(cls, 2)
		local now = os.clock()

		local statusTxt = "Standby"
		if not CONFIG.AutoFarm then
			statusTxt = "Off (" .. clsCap .. ")"
		elseif f.settlingGame then
			statusTxt = "Settling Rating..."
		elseif f.breakUntil > now then
			statusTxt = string.format("Breather (%.0fs left)", f.breakUntil - now)
		elseif not ClientCtx.WindowFocused then
			statusTxt = "Paused (Unfocused)"
		elseif f.throwArmed then
			if f.phase == "resigning" then
				statusTxt = "THROWING · Resigning..."
			elseif f.phase == "blunder" then
				statusTxt = string.format("THROWING · Blunder (%d/%d)", f.blunderMovesPlayed, f.maxBlunderMoves)
			elseif f.phase == "weak" then
				statusTxt = "THROWING · Weak Play"
			else
				statusTxt = string.format("THROW ARMED (mv %d)", f.throwStartMove)
			end
		elseif sess and sess.kind == "online" and not sess.over then
			statusTxt = "Farming (" .. clsCap .. " · Normal)"
		else
			statusTxt = "Auto-Queueing (" .. clsCap .. ")"
		end

		setUiLabel("FarmStatusLabel", "Status: " .. statusTxt)
		local netStr = (b.netElo >= 0) and ("+" .. tostring(b.netElo)) or tostring(b.netElo)
		local stopStr = (CONFIG.FarmStopAtElo and CONFIG.FarmStopAtElo > 0) and (" / " .. tostring(CONFIG.FarmStopAtElo)) or ""
		setUiLabel("FarmRatingLabel", string.format("Rating: %s%s (%s Elo)", curR and tostring(curR) or "--", stopStr, netStr))
		setUiLabel("FarmRecordLabel", string.format("Record: %dW · %dL · %dD (%d Ctrl)", b.wins, b.losses, b.draws, b.controlledLosses))
		setUiLabel("FarmCycleLabel", string.format("Loss Cycle: +%d / ~%d Elo", b.eloGainedSinceLoss, b.nextLossTargetElo))
		setUiLabel("FarmGuardLabel", "Guard: " .. (f.deferReason or (CONFIG.FarmKeepPositive and "Anti-Rungkat Active" or "Off")))
	end

	function Farm.tick(app, sess, now)
		local f = ClientCtx.Farm
		if not app then
			return
		end

		-- Detect new online session start (plus lazy backfill if ratings arrived slightly after teleport)
		if sess and sess.kind == "online" then
			local gid = tostring(sess.id or "")
			if f.gameRef ~= sess or (gid ~= "" and f.gameId ~= gid) then
				Farm.onSessionStart(app, sess)
			elseif not sess.over and getSessionPly(sess) <= 1 and (not f.preMyRating or not f.preOppRating) then
				local cls = f.activeClass or Farm.getSessionClass(app, sess)
				local myR, oppR = Farm.getSessionRatings(app, sess, cls)
				if myR and oppR then
					Farm.onSessionStart(app, sess)
				end
			end

			if sess.over then
				Farm.onSessionOver(app, sess)
			elseif CONFIG.AutoFarm and f.throwArmed and sess:isMyTurn() and not f.resignPending then
				local ply = getSessionPly(sess)
				local fullMove = math.floor(ply / 2) + 1
				local mode = CONFIG.FarmLossMode or "BlunderResign"

				-- Phase 1 -> Phase 2 transition
				if f.phase == "opening" and fullMove >= f.throwStartMove then
					f.phase = (mode == "PlayWeak") and "weak" or "blunder"
					scheduleRecalc()
				end

				-- Phase 3 Resign evaluation (strictly >= 14 plies so never an abort!)
				if ply >= 14 and fullMove >= f.resignMinMove and (f.phase == "blunder" or f.phase == "weak") then
					local myColor = sess.myColor or 1
					local curRes = ClientCtx.CurrentResult
					local rawCp = (curRes and curRes.evalCp) or ClientCtx.EvalWhiteCp or 0
					local myEvalCp = rawCp * myColor
					local mateVal = (curRes and curRes.mate) or ClientCtx.EvalMate
					local oppForcedMate = (mateVal ~= nil and (mateVal * myColor) < 0)
					local oppImmediateMate = oppForcedMate and math.abs(mateVal) <= 2

					local shouldResign = false
					if not oppImmediateMate then
						if mode == "BlunderResign" then
							shouldResign = (myEvalCp <= -450)
								or oppForcedMate
								or (f.blunderMovesPlayed >= f.maxBlunderMoves and myEvalCp <= -200)
								or (f.blunderMovesPlayed >= (f.maxBlunderMoves + 3))
						elseif mode == "LateResign" then
							shouldResign = (f.blunderMovesPlayed >= 1 and myEvalCp <= -320)
								or (f.blunderMovesPlayed >= 2)
						elseif mode == "PlayWeak" then
							shouldResign = (fullMove >= 20) and (myEvalCp <= -850 or oppForcedMate)
						end
					end

					if shouldResign then
						scheduleNaturalResign(app, sess)
					end
				end
			end
		elseif f.throwArmed then
			Farm.disarmThrow()
		end

		if now - f.lastUiUpdate >= 0.40 then
			f.lastUiUpdate = now
			Farm.refreshUi(app, sess)
		end
	end
end

local function findVisiblePuzzleNextButton(app)
	local pzPage = app and app.pages and app.pages.puzzles
	local root = pzPage and pzPage.frame
	if not root or not root.Visible then
		return nil
	end
	local function isAncestorChainVisible(obj)
		local cur = obj
		while cur and cur ~= root do
			if cur:IsA("GuiObject") and not cur.Visible then
				return false
			end
			cur = cur.Parent
		end
		return true
	end
	local fallbackBtn = nil
	for _, desc in ipairs(root:GetDescendants()) do
		if (desc:IsA("TextLabel") or desc:IsA("TextButton")) and (desc.Text == "Next" or desc.Text == "Try Again") then
			local cur = desc:IsA("GuiButton") and desc or desc.Parent
			while cur and cur ~= root do
				if cur:IsA("GuiButton") then
					if cur.Visible and cur.AbsoluteSize.X >= 30 and cur.AbsoluteSize.Y >= 20 and isAncestorChainVisible(cur) then
						if desc.Text == "Next" then
							return cur
						elseif not fallbackBtn then
							fallbackBtn = cur
						end
					end
					break
				end
				cur = cur.Parent
			end
		end
	end
	return fallbackBtn
end

local function tickAutoNextPuzzle(app, sess, now)
	if not CONFIG.AutoNextPuzzle or not app or not app.pages or app.pages.current ~= "puzzles" then
		ClientCtx.PuzzleDoneKey = ""
		ClientCtx.PuzzleDoneAt = 0
		return
	end
	local pz = (sess and sess.kind == "puzzle") and sess.pz or nil
	if pz and pz.busy then
		ClientCtx.PuzzleDoneKey = ""
		ClientCtx.PuzzleDoneAt = 0
		return
	end
	local isPuzzleEnded = pz and (pz.done == true or pz.missed == true or pz.wrong == true or pz.msg == "wrong") or false
	local preBtn = (not isPuzzleEnded) and findVisiblePuzzleNextButton(app) or nil
	if not isPuzzleEnded and not preBtn then
		ClientCtx.PuzzleDoneKey = ""
		ClientCtx.PuzzleDoneAt = 0
		return
	end

	local pState = (pz and pz.done and "done") or (pz and "missed") or "retry"
	local pKey = tostring(sess) .. "|" .. tostring(pz and pz.data and pz.data.id or "") .. "|" .. pState
	if ClientCtx.PuzzleDoneKey ~= pKey then
		ClientCtx.PuzzleDoneKey = pKey
		ClientCtx.PuzzleDoneAt = now
		ClientCtx.PuzzleNextDelay = randTriangular(0.95, 1.55)
		return
	end
	if (now - ClientCtx.PuzzleDoneAt) < (ClientCtx.PuzzleNextDelay or 1.15) then
		return
	end
	if (now - (ClientCtx.PuzzleNextClickAt or 0)) < 3.2 then
		return
	end
	local safeIn = isSafeToSendInput()
	if not safeIn then
		return
	end

	local nextBtn = findVisiblePuzzleNextButton(app)
	if not nextBtn then
		return
	end

	ClientCtx.PuzzleNextClickAt = now
	task.spawn(function()
		if not ClientCtx.Alive or not CONFIG.AutoNextPuzzle then
			return
		end
		local inset = GuiService:GetGuiInset()
		local btnPos = nextBtn.AbsolutePosition + inset
		local btnSz = nextBtn.AbsoluteSize
		if btnSz.X < 30 or btnSz.Y < 20 then
			return
		end
		local pt = Vector2.new(btnPos.X + btnSz.X * 0.5, btnPos.Y + btnSz.Y * 0.5)
		ensureBoardUnoccluded(pt, pt, inset)
		if isPointOverBadge(pt, inset) and HUD.root then
			HUD.tempHiddenForClick = true
			HUD.root.Visible = false
			pcall(function() RunService.RenderStepped:Wait() end)
		end
		local jx = (math.random() * 2 - 1) * math.min(8, btnSz.X * 0.14)
		local jy = (math.random() * 2 - 1) * math.min(5, btnSz.Y * 0.16)
		pcall(sendSafeClick, pt.X + jx, pt.Y + jy, false)
		HUD.tempHiddenForClick = false
	end)
end

local function tickAutoFindMatch(app, sess, now)
	if (not CONFIG.AutoFindMatch and not CONFIG.AutoFarm) or not app or not app.profile then
		ClientCtx.Farm.idleSince = 0
		return
	end
	if app.searching or app.joining then
		return
	end
	if type(app.inLiveGame) == "function" and app.inLiveGame() then
		ClientCtx.AutoFindOverAt = 0
		ClientCtx.Farm.idleSince = 0
		return
	end
	-- Do not interfere while enrolled in a running Tournament bracket
	if Farm.isTournamentMatch and Farm.isTournamentMatch(app, sess) then
		return
	end
	-- v2.1.0 Fix #4: Pause queueing while window is unfocused if AutoPlay/AutoFarm is active (prevents AFK timeouts & bl=1)
	if (CONFIG.AutoPlay or CONFIG.AutoFarm) and not ClientCtx.WindowFocused then
		return
	end
	-- Wait for post-game Elo delta settle & periodic human breather
	if ClientCtx.Farm.settlingGame then
		return
	end
	if CONFIG.AutoFarm and ClientCtx.Farm.breakUntil > now then
		setPulseStatus("Farm · Breather", string.format("Next queue in %.0fs", ClientCtx.Farm.breakUntil - now))
		return
	end
	-- Check Target Elo Cap before queueing
	if CONFIG.AutoFarm and (CONFIG.FarmStopAtElo or 0) > 0 then
		local cls = Farm.getSessionClass(app, sess)
		local curR = Farm.getProfileRating(app, cls)
		if curR and curR >= CONFIG.FarmStopAtElo then
			if Toggles.AutoFarm then Toggles.AutoFarm:SetValue(false) end
			return
		end
	end

	local canQueue = false
	if not sess or sess.kind == "idle" then
		-- Enforce settle delay on idle so startup / post-teleport doesn't fire on frame 1
		if ClientCtx.Farm.idleSince == 0 then
			ClientCtx.Farm.idleSince = now
		end
		local idleNeed = CONFIG.AutoFarm and 2.2 or 1.8
		if (now - ClientCtx.Farm.idleSince) >= idleNeed then
			canQueue = true
		end
	elseif sess.kind == "online" and sess.over then
		ClientCtx.Farm.idleSince = 0
		if ClientCtx.AutoFindOverAt == 0 then
			ClientCtx.AutoFindOverAt = now
			if ClientCtx.Farm.nextQueueDelay <= 0 then
				ClientCtx.Farm.nextQueueDelay = CONFIG.AutoFarm and randTriangular(3.0, 9.0) or randTriangular(2.4, 4.2)
			end
		end
		if (now - ClientCtx.AutoFindOverAt) >= math.max(2.0, ClientCtx.Farm.nextQueueDelay or 3.0) then
			canQueue = true
		end
	else
		ClientCtx.AutoFindOverAt = 0
		ClientCtx.Farm.idleSince = 0
	end

	if canQueue and (now - ClientCtx.AutoFindLastQueueAt >= 5.0) and type(app.startSearch) == "function" then
		local tc = (CONFIG.AutoFindTc == "Selected") and app.selectedTc or CONFIG.AutoFindTc
		if tc == nil then
			return
		end
		ClientCtx.AutoFindLastQueueAt = now
		ClientCtx.AutoFindOverAt = 0
		ClientCtx.Farm.idleSince = 0
		ClientCtx.Farm.nextQueueDelay = 0
		if app.modals and type(app.modals.closeAll) == "function" then
			pcall(app.modals.closeAll)
		end
		pcall(app.startSearch, tc)
	end
end

local function updateHudReadout(sess, res, thinking)
	if not sess or sess.kind == "idle" then
		setUiLabel("MatchLabel", "Match: Idle")
		setUiLabel("EngineLabel", "Active Engine: Standby (" .. CONFIG.EngineMode .. ")")
		setUiLabel("OpponentLabel", "Opponent: --")
		setUiLabel("BestMoveLabel", "Best Move: --")
		setUiLabel("EvalLabel", "Eval: 0.00  ·  Ready")
		setUiLabel("LineLabel", "Line: Start a match, bot game, or puzzle.")
		setPulseStatus("Idle", "Standby · " .. CONFIG.EngineMode)
		updateEngineBadge("Standby · " .. CONFIG.EngineMode, "idle", sess, nil, false)
		return
	end

	local kindCap = string.upper(string.sub(sess.kind, 1, 1)) .. string.sub(sess.kind, 2)
	local sideTxt = (sess.myColor == 1 and "White") or (sess.myColor == -1 and "Black") or (sess.engine.side == 1 and "White" or "Black")
	local turnTxt = sess.over and "Finished"
		or (sess.myColor == nil and (sideTxt .. " to move"))
		or (sess:isMyTurn() and ("Your Turn (" .. sideTxt .. ")") or "Opponent's Turn")

	setUiLabel("MatchLabel", "Match: " .. kindCap .. " · " .. turnTxt)
	setUiLabel("OpponentLabel", formatOpponentLabel(sess))

	local turboTag = ""
	if CONFIG.AutoFarm and ClientCtx.Farm.throwArmed and sess.kind == "online" then
		turboTag = (ClientCtx.Farm.phase == "resigning") and " · Resign" or " · Farm"
	elseif CONFIG.AntiEngineTurbo and sess.kind == "online" then
		if ClientCtx.Opp.spectatorPaused and (ClientCtx.Opp.spectators or 0) > 0 then
			turboTag = string.format(" · Turbo Pause (%d spec)", ClientCtx.Opp.spectators)
		elseif ClientCtx.Opp.turboActive then
			turboTag = " · Turbo"
		elseif ClientCtx.Opp.suspect then
			turboTag = " · Suspect"
		elseif (ClientCtx.Opp.spectators or 0) > 0 then
			turboTag = string.format(" · %d spec", ClientCtx.Opp.spectators)
		end
	end

	if thinking then
		local activeName = ClientCtx.ActiveEngine or CONFIG.EngineMode
		setUiLabel("EngineLabel", "Active Engine: " .. activeName .. turboTag .. " (Thinking...)")
		setUiLabel("BestMoveLabel", "Best Move: Calculating...")
		setUiLabel("EvalLabel", "Eval: --")
		setPulseStatus("Thinking", activeName .. turboTag)
		updateEngineBadge(activeName .. turboTag .. " ...", "thinking", sess, nil, true)
		return
	end

	if res then
		local engName = res.engineLabel or res.source or "Engine"
		local engKind = (ClientCtx.Opp.turboActive and CONFIG.AntiEngineTurbo and sess.kind == "online" and "turbo")
			or (res.engineKind or "stockfish")
		local depthTag = (res.depth and res.depth > 0 and res.depth < 99) and (" d" .. tostring(res.depth)) or ""
		local msTag = (res.ms and res.ms >= 0) and (" · " .. tostring(res.ms) .. "ms") or ""

		setUiLabel("EngineLabel", "Active Engine: " .. engName .. depthTag .. msTag .. turboTag)
		local shortCoords = string.sub(res.best, 1, 2) .. " → " .. string.sub(res.best, 3, 4) .. (res.promoChar and ("=" .. res.promoChar) or "")
		setUiLabel("BestMoveLabel", "Best Move: " .. (res.san or res.best) .. "  (" .. shortCoords .. ")")
		local evStr = formatEvalText(res.evalCp, res.mate)
		setUiLabel("EvalLabel", "Eval: " .. evStr)
		setUiLabel("LineLabel", "Line: " .. table.concat(res.pv or { res.best }, "  "))
		ClientCtx.EvalWhiteCp = res.evalCp or 0
		ClientCtx.EvalMate = res.mate
		updateEvalBarVisual(res.evalCp, res.mate, ClientCtx.Board and ClientCtx.Board.flipped == true)
		setPulseStatus(engName .. turboTag, (res.san or res.best) .. " (" .. evStr .. ")" .. depthTag)
		updateEngineBadge(engName .. depthTag .. msTag .. turboTag, engKind, sess, res, false)
	else
		local isTerminal = (ClientCtx.TerminalKey ~= "" and ClientCtx.TerminalKey == ClientCtx.LastKey)
		local prefetching = (ClientCtx.PrefetchDone ~= nil and not ClientCtx.PrefetchDone.done)
		local isPuzzleMissed = (sess.kind == "puzzle" and sess.pz and not sess.pz.done and (sess.pz.missed or sess.pz.wrong or sess.pz.msg == "wrong"))
		local isPuzzleDone = (sess.kind == "puzzle" and sess.pz and (sess.pz.done or (CONFIG.AutoNextPuzzle and isPuzzleMissed)))
		local waitTxt = (sess.kind == "puzzle" and sess.pz and sess.pz.done) and "Puzzle · Selesai"
			or (isPuzzleDone and "Puzzle · Gagal")
			or ((sess.kind == "puzzle" or sess.kind == "rush") and "Puzzle · Giliran Lawan")
			or (isTerminal and "Posisi Akhir")
			or (prefetching and "Ponder Prefetch...")
			or ("Menunggu · " .. CONFIG.EngineMode)
		setUiLabel("EngineLabel", "Active Engine: " .. waitTxt .. turboTag)
		setUiLabel("BestMoveLabel", (sess.over or isTerminal or isPuzzleDone) and "Best Move: Finished" or "Best Move: Waiting...")
		setUiLabel("EvalLabel", "Eval: --")
		setUiLabel("LineLabel", "Line: --")
		setPulseStatus((sess.over or isTerminal or isPuzzleDone) and "Finished" or "Waiting", kindCap .. " · " .. turnTxt)
		local badgeKind = (isPuzzleDone and "puzzle")
			or ((ClientCtx.Opp.turboActive and CONFIG.AntiEngineTurbo and sess.kind == "online") and "turbo")
			or "idle"
		updateEngineBadge(((sess.over or isTerminal) and "Game Over" or waitTxt) .. turboTag, badgeKind, sess, nil, false)
	end
end

triggerRecalc = function(force)
	if not ClientCtx.Alive then return end
	local app = ClientCtx.App
	if not app then return end
	local sess = app.session
	if not sess or sess.kind == "idle" or not sess.engine then
		if ClientCtx.LastKey ~= "IDLE" or ClientCtx.LastSessionRef ~= nil then
			ClientCtx.LastSessionRef = nil
			ClientCtx.LastSessionId = nil
			ClientCtx.SessionStartedAt = 0
			ClientCtx.LastKey = "IDLE"
			ClientCtx.TerminalKey = ""
			ClientCtx.LastAutoKey = ""
			ClientCtx.AutoGen += 1
			ClientCtx.AutoPending = false
			ClientCtx.AutoRetryAfter = 0
			ClientCtx.SearchGen += 1
			ClientCtx.Searching = false
			ClientCtx.ActiveStage = nil
			ClientCtx.CurrentResult = nil
			ClientCtx.LastArrowSig = ""
			cancelPrefetchState()
			updateHudReadout(sess, nil, false)
		end
		return
	end

	-- Cleanly reset stale AutoPlay / turn ClientCtx whenever a brand-new game session starts (rematch, bot, tournament round)!
	local curSessId = tostring(sess.id or "")
	if sess ~= ClientCtx.LastSessionRef or curSessId ~= ClientCtx.LastSessionId then
		ClientCtx.LastSessionRef = sess
		ClientCtx.LastSessionId = curSessId
		ClientCtx.SessionStartedAt = os.clock()
		ClientCtx.LastAutoKey = ""
		ClientCtx.AutoGen += 1
		ClientCtx.AutoPending = false
		ClientCtx.AutoPendingAt = 0
		ClientCtx.AutoExpectedWait = 0
		ClientCtx.AutoRetryAfter = 0
		ClientCtx.LastKey = ""
		ClientCtx.TerminalKey = ""
		ClientCtx.CurrentResult = nil
		ClientCtx.LastEvalCp = nil
		ClientCtx.LastEvalFlip = nil
		ClientCtx.MissingResultSince = 0
		ClientCtx.LastArrowSig = ""
		ClientCtx.ActiveStage = nil
		updateEvalBarVisual(0, nil, ClientCtx.Board and ClientCtx.Board.flipped == true)
		force = true
	end

	-- Use displayed ply for analysis/review, live engine for active games
	local eng = (sess.kind == "analysis" or sess.kind == "review") and sess:engineAt(sess.viewPly) or sess.engine
	local fen = eng:getFen()
	local isMyTurnNow = (type(sess.isMyTurn) == "function") and (sess:isMyTurn() == true) or false
	local plyCount = getSessionPly(sess)
	local key = table.concat({
		tostring(sess),
		curSessId,
		tostring(sess.kind),
		tostring(sess.myColor),
		tostring(isMyTurnNow),
		tostring(plyCount),
		tostring(sess.viewPly),
		tostring(sess.over),
		fen,
		CONFIG.EngineMode,
		CONFIG.PlayStyle,
		tostring(CONFIG.AutoAdapt),
		tostring(CONFIG.AutoFarm),
		tostring(ClientCtx.Farm.phase),
		tostring(CONFIG.StockfishDepth),
		tostring(CONFIG.LuauMaxDepth),
		tostring(CONFIG.OnlyMyTurn),
	}, "|")

	if not force and key == ClientCtx.LastKey then
		return
	end
	if force then
		-- v2.1.0 Fix #1: clear LastAutoKey & AutoRetryAfter so forced recalc never deadlocks AutoPlay
		ClientCtx.AutoGen += 1
		ClientCtx.AutoPending = false
		ClientCtx.LastAutoKey = ""
		ClientCtx.AutoRetryAfter = 0
	end
	ClientCtx.LastKey = key
	ClientCtx.SearchGen += 1
	local myGen = ClientCtx.SearchGen
	ClientCtx.CurrentResult = nil
	ClientCtx.LastArrowSig = ""
	ClientCtx.MissingResultSince = 0

	if sess.over or not CONFIG.Enabled or ClientCtx.Farm.resignPending or ClientCtx.Farm.phase == "resigning" then
		ClientCtx.Searching = false
		ClientCtx.ActiveStage = nil
		ClientCtx.TerminalKey = ""
		if not ClientCtx.Farm.resignPending and ClientCtx.Farm.phase ~= "resigning" then
			updateHudReadout(sess, nil, false)
		end
		return
	end

	if CONFIG.OnlyMyTurn and sess.myColor ~= nil and not sess:isMyTurn() then
		ClientCtx.Searching = false
		ClientCtx.ActiveStage = nil
		ClientCtx.TerminalKey = ""
		updateHudReadout(sess, nil, false)
		return
	end

	-- Terminal position guard (checkmate/stalemate): skip API calls & Watchdog #2 spam in Analysis/Review
	local okTerm, isTerminal = pcall(function()
		local tb = PureChess.new(fen)
		return #tb:legalMoves() == 0
	end)
	if okTerm and isTerminal then
		ClientCtx.TerminalKey = key
		ClientCtx.Searching = false
		ClientCtx.ActiveStage = nil
		ClientCtx.MissingResultSince = 0
		updateHudReadout(sess, nil, false)
		return
	end
	ClientCtx.TerminalKey = ""

	ClientCtx.Searching = true
	ClientCtx.SearchStartedAt = os.clock()
	ClientCtx.ActiveStage = nil
	ClientCtx.ActiveEngine = (CONFIG.EngineMode == "Luau") and "Offline Luau"
		or ((CONFIG.EngineMode == "LocalWS") and "Local Stockfish WS"
			or ((hasVpsConfigured() and os.clock() >= ClientCtx.VpsCooldownUntil) and "Stockfish 19 VPS" or "Stockfish Cloud"))
	ClientCtx.ActiveEngineKind = "thinking"
	updateHudReadout(sess, nil, true)

	task.spawn(function()
		local okSolve, res = pcall(solvePosition, fen, sess, myGen, function(stageLabel)
			if ClientCtx.Alive and myGen == ClientCtx.SearchGen then
				ClientCtx.ActiveEngine = stageLabel
				updateHudReadout(sess, nil, true)
			end
		end)
		if not ClientCtx.Alive or myGen ~= ClientCtx.SearchGen then
			return
		end
		ClientCtx.Searching = false
		ClientCtx.ActiveStage = nil
		if not okSolve then
			res = nil
		end
		ClientCtx.CurrentResult = res
		if res then
			if sess:isMyTurn() then
				local rawTopCp = (type(res.lines) == "table" and res.lines[1] and res.lines[1].evalCp) or res.evalCp
				res.evalSwing = (ClientCtx.LastEvalCp ~= nil and rawTopCp ~= nil) and math.abs(rawTopCp - ClientCtx.LastEvalCp) or 0
				ClientCtx.LastEvalCp = rawTopCp
				ClientCtx.LastMyTurnResult = res

				if res.source == "FarmBlunder" and ClientCtx.Farm.throwArmed and ClientCtx.Farm.lastBlunderPly ~= plyCount then
					ClientCtx.Farm.lastBlunderPly = plyCount
					ClientCtx.Farm.blunderMovesPlayed += 1
				end

				local isSfSrc = isStockfishSource(res.source)

				-- Pre-seed expectedByPly[plyNow + 2] for Stockfish results so <0.13s premove +2 ply jumps are never missed!
				if sess.kind == "online" and isSfSrc and type(res.best) == "string" and #res.best >= 4 and type(res.ponder) == "string" and #res.ponder >= 4 then
					pcall(function()
						local sb = PureChess.new(fen)
						local sm = sb:moveFromUci(res.best)
						if sm then
							sb:makeMove(sm)
							ClientCtx.Opp.expectedByPly[plyCount + 2] = {
								uci = res.ponder,
								myUci = res.best,
								myCapture = res.isCapture == true,
								myToSq = string.sub(res.best, 3, 4),
								oppFen = sb:getFen(),
								source = res.source,
							}
						end
					end)
				end

				-- Opponent Blunder Check: gated on ply >= 9, Stockfish-only prev+cur sources, oppUci ~= exp.uci, and rolling capped penalty
				if sess.kind == "online" and sess.myColor and isSfSrc and rawTopCp ~= nil and res.mate == nil then
					local myEvalNow = rawTopCp * sess.myColor
					local prevMe = ClientCtx.Opp.lastEvalForMe
					local prevSf = isStockfishSource(ClientCtx.Opp.lastEvalSource)
					if plyCount >= 9 and prevSf and prevMe ~= nil and math.abs(prevMe) < 500 and (myEvalNow - prevMe) >= 200 then
						local oppUci = (type(sess.ucis) == "table" and plyCount >= 1) and sess.ucis[plyCount] or nil
						local oppExp = ClientCtx.Opp.expectedByPly[plyCount]
						local matchedExp = (type(oppExp) == "table" and oppExp.uci ~= nil and oppUci == oppExp.uci)
						if not matchedExp then
							ClientCtx.Opp.blunders = (ClientCtx.Opp.blunders or 0) + 1
							ClientCtx.Opp.blunderPenalty = math.min(56, (ClientCtx.Opp.blunderPenalty or 0) + 28)
							ClientCtx.Opp.streak = 0
							recomputeOpponentSuspicion()
							setUiLabel("OpponentLabel", formatOpponentLabel(sess))
						end
					end
					ClientCtx.Opp.lastEvalForMe = myEvalNow
					ClientCtx.Opp.lastEvalSource = res.source
				end
			end
			ClientCtx.ActiveEngine = res.engineLabel or res.source or CONFIG.EngineMode
			ClientCtx.ActiveEngineKind = res.engineKind or "stockfish"
			ClientCtx.MissingResultSince = 0
		end
		ClientCtx.LastArrowSig = ""
		updateHudReadout(sess, res, false)

		if res and CONFIG.AutoPlay and ClientCtx.LastAutoKey ~= key then
			performSafeAutoMove(sess, res, key)
		end
	end)
end

-- Multi-Layer Stuck-Protection Watchdogs (guarantees solver & AutoPlay never freeze)
local function tickWatchdogs(app, sess, now)
	if not app or not sess or sess.kind == "idle" or sess.over then
		ClientCtx.MissingResultSince = 0
		return
	end

	local needMove = CONFIG.Enabled and (not CONFIG.OnlyMyTurn or sess.myColor == nil or sess:isMyTurn())

	-- 0. Tournament / Background-Page Start Detection:
	-- When a live online/tournament game starts while sitting on the Tournament/Home page (keepTourPanel),
	-- switch to the game board automatically if Auto Play is ON so move 1 never times out hidden behind the bracket!
	if CONFIG.AutoPlay and sess.kind == "online" and sess:isMyTurn() and app.pages and app.pages.current ~= "game" then
		if (now - ClientCtx.SessionStartedAt) >= 0.35 and (now - ClientCtx.LastPageSwitchAt) >= 2.0 and type(app.pages.show) == "function" then
			ClientCtx.LastPageSwitchAt = now
			pcall(app.pages.show, "game")
		end
	end

	-- 1. Hard Search Timeout Watchdog (aligned above VPS+Cloud+Luau chain; penalizes ONLY stalled ActiveStage)
	if ClientCtx.Searching then
		local maxWait = (CONFIG.AntiEngineTurbo and ClientCtx.Opp.turboActive) and 3.5 or 6.0
		if ClientCtx.SearchStartedAt > 0 and (now - ClientCtx.SearchStartedAt) > maxWait then
			local stalledStage = ClientCtx.ActiveStage
			ClientCtx.SearchGen += 1
			ClientCtx.Searching = false
			ClientCtx.ActiveStage = nil
			if stalledStage == "vps" then
				ClientCtx.VpsFailStreak += 1
				if ClientCtx.VpsFailStreak >= 2 then
					ClientCtx.VpsCooldownUntil = now + 12
				end
			elseif stalledStage == "cloud" then
				ClientCtx.SfFailStreak += 1
				if ClientCtx.SfFailStreak >= 2 then
					ClientCtx.SfCooldownUntil = now + 15
				end
			end
			ClientCtx.LastKey = ""
			triggerRecalc(true)
			return
		end
	end

	-- 2. Empty-Result Recovery Watchdog (skips terminal checkmate/stalemate plies!)
	if needMove and (not ClientCtx.Searching) and ClientCtx.CurrentResult == nil and ClientCtx.TerminalKey ~= ClientCtx.LastKey then
		if ClientCtx.MissingResultSince == 0 then
			ClientCtx.MissingResultSince = now
		elseif (now - ClientCtx.MissingResultSince) >= 0.75 then
			ClientCtx.MissingResultSince = 0
			ClientCtx.LastKey = ""
			triggerRecalc(true)
			return
		end
	else
		ClientCtx.MissingResultSince = 0
	end

	-- 3. AutoPlay Deadlock Watchdog (clears stale AutoPending & bumps AutoGen so old coroutines cannot clobber)
	if ClientCtx.AutoPending then
		local maxPending = math.max((ClientCtx.AutoExpectedWait or 0) + 5.0, math.max(CONFIG.AutoDelayMin or 1, CONFIG.AutoDelayMax or 5) + 5.5)
		if ClientCtx.AutoPendingAt > 0 and (now - ClientCtx.AutoPendingAt) > maxPending then
			ClientCtx.AutoGen += 1
			ClientCtx.AutoPending = false
			ClientCtx.AutoExpectedWait = 0
			ClientCtx.LastAutoKey = ""
		end
	elseif CONFIG.AutoPlay and ClientCtx.CurrentResult and sess:isMyTurn() and ClientCtx.LastAutoKey ~= ClientCtx.LastKey then
		-- 4. Missed AutoPlay Turn Trigger
		performSafeAutoMove(sess, ClientCtx.CurrentResult, ClientCtx.LastKey)
	end
end

-- Cross-Server Teleport Persistence (re-queues BeverlyHub & flushes Farm ClientCtx on RoChess match teleports)
if LocalPlayer and LocalPlayer.OnTeleport then
	trackConn(LocalPlayer.OnTeleport:Connect(function(tpState)
		if not ClientCtx.Alive then
			return
		end
		if tpState == Enum.TeleportState.Failed then
			ClientCtx.TeleportQueued = false
			return
		end
		-- v2.1.0 Fix #3: handle RequestedFromServer (server-initiated TeleportAsync) + Started/InProgress
		if tpState == Enum.TeleportState.RequestedFromServer
			or tpState == Enum.TeleportState.Started
			or tpState == Enum.TeleportState.InProgress
		then
			if Farm.saveState then
				Farm.saveState(true)
			end
			if CONFIG.AutoReloadOnTeleport and not ClientCtx.TeleportQueued and type(queueOnTeleport) == "function" then
				ClientCtx.TeleportQueued = true
				local okQ = pcall(queueOnTeleport, getTeleportLoaderSource())
				if not okQ then
					ClientCtx.TeleportQueued = false
				end
			end
		end
	end))
end

-- Cleanup routine (wired bidirectionally with Library:OnUnload)
local unloading = false
cleanup = function()
	if unloading then return end
	unloading = true
	ClientCtx.Alive = false
	ClientCtx.Unloaded = true
	-- Bump the epoch so any surviving loop exits on its next tick
	rawset(globalEnv, "__RoChessSessionEpoch", (tonumber(rawget(globalEnv, "__RoChessSessionEpoch")) or 0) + 1)
	ClientCtx.SearchGen += 1
	ClientCtx.AutoGen += 1
	ClientCtx.Farm.resignGen += 1
	if Farm.saveState then
		Farm.saveState(false)
	end
	cancelPrefetchState()
	for _, conn in ipairs(ClientCtx.Connections) do
		pcall(function() conn:Disconnect() end)
	end
	table.clear(ClientCtx.Connections)
	clearArrows()
	pcall(function() overlayGui:Destroy() end)
	if arrowHeadImageObj then
		pcall(function() arrowHeadImageObj:Destroy() end)
	end
	if globalEnv.__RoChessHubCleanup == cleanup then
		globalEnv.__RoChessHubCleanup = nil
	end
	if Library and not Library.Unloaded and type(Library.Unload) == "function" then
		pcall(function() Library:Unload() end)
	end
end
globalEnv.__RoChessHubCleanup = cleanup
Library:OnUnload(cleanup)

-- Startup (persistent retry while ClientCtx.Alive) & Per-Frame Ply Watcher + 0.10s Periodic Loop
task.spawn(function()
	-- Yield 1 frame so SaveManager autoload deferred callbacks settle before initial recalc
	task.wait()
	if Farm.loadState then Farm.loadState() end
	if Farm.applyTeleportResume then Farm.applyTeleportResume() end
	syncConfigFromUI()

	local tries = 0
	while ClientCtx.Alive and not connectToRoChess() do
		tries += 1
		if tries == 20 then
			setUiLabel("MatchLabel", "Match: Waiting for RoChess client...")
		end
		task.wait(tries <= 20 and 0.25 or 1.0)
	end
	if not ClientCtx.Alive or not ClientCtx.App then
		return
	end

	ClientCtx.Board = ClientCtx.App.board
	if Farm.refreshUi then Farm.refreshUi(ClientCtx.App, ClientCtx.App.session) end
	updateHudReadout(ClientCtx.App.session, nil, false)
	triggerRecalc(true)

	local lastCheck = 0
	local lastFramePly = -1
	local lastFrameSess = nil
	local lastFrameTurn = nil

	trackConn(RunService.RenderStepped:Connect(function()
		if not ClientCtx.Alive then return end
		local app = ClientCtx.App
		ClientCtx.Board = app and app.board
		renderOverlay()
		local now = os.clock()
		local sess = app and app.session

		-- Lightweight per-frame ply/turn change detector (catches <0.13s premoves & +2 ply jumps immediately)
		local curPly = getSessionPly(sess)
		local curTurn = (sess and type(sess.isMyTurn) == "function") and (sess:isMyTurn() == true) or nil
		local plyChanged = (sess ~= lastFrameSess) or (curPly ~= lastFramePly) or (curTurn ~= lastFrameTurn)
		if plyChanged then
			lastFrameSess = sess
			lastFramePly = curPly
			lastFrameTurn = curTurn
			updateOpponentDetector(sess)
			if Farm.tick then Farm.tick(app, sess, now) end
			triggerRecalc(false)
		end

		-- Periodic watchdogs, Auto-Farm Elo, live FYI ticker & clock checks at 0.10s
		if now - lastCheck >= 0.10 then
			lastCheck = now
			if not plyChanged then
				updateOpponentDetector(sess)
				if Farm.tick then Farm.tick(app, sess, now) end
				triggerRecalc(false)
			end
			tickWatchdogs(app, sess, now)
			tickAutoFindMatch(app, sess, now)
			tickAutoNextPuzzle(app, sess, now)
			-- Live-refresh Coach speech & mood every ~0.35s so clock/breather/draw callouts stay fresh
			if HUD.root and HUD.root.Visible and (now - (HUD.lastFyiAt or 0)) >= 0.35 then
				HUD.lastFyiAt = now
				local mood, msg, fyiCol = computeLiveFyi(sess, ClientCtx.CurrentResult, ClientCtx.Searching)
				HUD.say(msg, mood, fyiCol)
			end
		end
	end))
end)

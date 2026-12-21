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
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

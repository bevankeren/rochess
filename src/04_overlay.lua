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
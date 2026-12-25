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

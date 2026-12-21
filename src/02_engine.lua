-- 2. INDEPENDENT PURE LUAU CHESS ENGINE (ZERO DEPENDENCY ON GAME'S Chess.Bot)
-- ============================================================================
local PureChess = {}
do
	local band = bit32.band
	local bxor = bit32.bxor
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

	-- Zobrist Keys (deterministic)
	local zRng = Random.new(20261125)
	local Z_PC1 = table.create(13 * 120, 0)
	local Z_PC2 = table.create(13 * 120, 0)
	for p = -6, 6 do
		for sq = 1, 120 do
			local k = (p + 6) * 120 + sq
			Z_PC1[k] = zRng:NextInteger(0, 2147483647)
			Z_PC2[k] = zRng:NextInteger(0, 2147483647)
		end
	end
	local Z_SIDE1 = zRng:NextInteger(0, 2147483647)
	local Z_SIDE2 = zRng:NextInteger(0, 2147483647)
	local Z_CASTLE1, Z_CASTLE2 = {}, {}
	for c = 0, 15 do
		Z_CASTLE1[c] = zRng:NextInteger(0, 2147483647)
		Z_CASTLE2[c] = zRng:NextInteger(0, 2147483647)
	end
	local Z_EP1, Z_EP2 = {}, {}
	for f = 0, 7 do
		Z_EP1[f] = zRng:NextInteger(0, 2147483647)
		Z_EP2[f] = zRng:NextInteger(0, 2147483647)
	end

	-- PeSTO Tapered Evaluation Tables (MG & EG, a8=1 .. h1=64)
	local MG_VAL = { 82, 337, 365, 477, 1025, 0 }
	local EG_VAL = { 94, 281, 297, 512, 936, 0 }
	local PHASE_W = { 0, 1, 1, 2, 4, 0 }
	local MVV_VAL = { 100, 320, 330, 500, 900, 20000 }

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
			h1 = 0,
			h2 = 0,
			uMove = {},
			uCap = {},
			uCastle = {},
			uEp = {},
			uHalf = {},
			uH1 = {},
			uH2 = {},
			posH1 = {},
			posH2 = {},
		}, Board)
		self:loadFen(fen or "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
		return self
	end

	function Board:computeHash()
		local h1, h2 = 0, 0
		local b = self.board
		for i = 1, 64 do
			local sq = SQUARES[i]
			local pc = b[sq]
			if pc ~= 0 then
				local k = (pc + 6) * 120 + sq
				h1 = bxor(h1, Z_PC1[k])
				h2 = bxor(h2, Z_PC2[k])
			end
		end
		if self.side == -1 then
			h1 = bxor(h1, Z_SIDE1)
			h2 = bxor(h2, Z_SIDE2)
		end
		h1 = bxor(h1, Z_CASTLE1[self.castling])
		h2 = bxor(h2, Z_CASTLE2[self.castling])
		if self.ep ~= 0 then
			local f = (self.ep - 2) % 10
			h1 = bxor(h1, Z_EP1[f])
			h2 = bxor(h2, Z_EP2[f])
		end
		self.h1 = h1
		self.h2 = h2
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
		self:computeHash()
		self.posH1[0] = self.h1
		self.posH2[0] = self.h2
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
		self.uH1[ply] = self.h1
		self.uH2[ply] = self.h2

		local h1, h2 = self.h1, self.h2
		if self.ep ~= 0 then
			local f = (self.ep - 2) % 10
			h1 = bxor(h1, Z_EP1[f])
			h2 = bxor(h2, Z_EP2[f])
			self.ep = 0
		end
		h1 = bxor(h1, Z_CASTLE1[self.castling])
		h2 = bxor(h2, Z_CASTLE2[self.castling])

		local pc = b[fromSq]
		local kFrom = (pc + 6) * 120 + fromSq
		h1 = bxor(h1, Z_PC1[kFrom])
		h2 = bxor(h2, Z_PC2[kFrom])
		b[fromSq] = EMPTY

		if cap ~= EMPTY then
			local kCap = (cap + 6) * 120 + toSq
			h1 = bxor(h1, Z_PC1[kCap])
			h2 = bxor(h2, Z_PC2[kCap])
		end

		local placed = (promo ~= 0) and (promo * side) or pc
		b[toSq] = placed
		local kTo = (placed + 6) * 120 + toSq
		h1 = bxor(h1, Z_PC1[kTo])
		h2 = bxor(h2, Z_PC2[kTo])

		if abs(pc) == KING then
			self.kingSq[side] = toSq
		end

		if flag == F_EP then
			local capSq = toSq - side * 10
			local epPc = b[capSq]
			b[capSq] = EMPTY
			local kEp = (epPc + 6) * 120 + capSq
			h1 = bxor(h1, Z_PC1[kEp])
			h2 = bxor(h2, Z_PC2[kEp])
		elseif flag == F_DOUBLE then
			self.ep = fromSq + side * 10
			local f = (self.ep - 2) % 10
			h1 = bxor(h1, Z_EP1[f])
			h2 = bxor(h2, Z_EP2[f])
		elseif flag == F_OO then
			local rFrom = (side == 1) and 29 or 99
			local rTo = (side == 1) and 27 or 97
			local rk = b[rFrom]
			b[rFrom] = EMPTY
			b[rTo] = rk
			local k1 = (rk + 6) * 120 + rFrom
			local k2 = (rk + 6) * 120 + rTo
			h1 = bxor(h1, bxor(Z_PC1[k1], Z_PC1[k2]))
			h2 = bxor(h2, bxor(Z_PC2[k1], Z_PC2[k2]))
		elseif flag == F_OOO then
			local rFrom = (side == 1) and 22 or 92
			local rTo = (side == 1) and 25 or 95
			local rk = b[rFrom]
			b[rFrom] = EMPTY
			b[rTo] = rk
			local k1 = (rk + 6) * 120 + rFrom
			local k2 = (rk + 6) * 120 + rTo
			h1 = bxor(h1, bxor(Z_PC1[k1], Z_PC1[k2]))
			h2 = bxor(h2, bxor(Z_PC2[k1], Z_PC2[k2]))
		end

		self.castling = band(self.castling, band(CASTLE_MASK[fromSq], CASTLE_MASK[toSq]))
		h1 = bxor(h1, Z_CASTLE1[self.castling])
		h2 = bxor(h2, Z_CASTLE2[self.castling])

		if abs(pc) == PAWN or cap ~= EMPTY or flag == F_EP then
			self.halfmove = 0
		else
			self.halfmove += 1
		end
		if side == -1 then
			self.fullmove += 1
		end

		self.side = -side
		self.h1 = bxor(h1, Z_SIDE1)
		self.h2 = bxor(h2, Z_SIDE2)
		self.posH1[ply] = self.h1
		self.posH2[ply] = self.h2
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
		self.h1 = self.uH1[ply]
		self.h2 = self.uH2[ply]
		if side == -1 then
			self.fullmove -= 1
		end
	end

	function Board:makeNull()
		local ply = self.ply + 1
		self.ply = ply
		self.uMove[ply] = 0
		self.uCap[ply] = 0
		self.uCastle[ply] = self.castling
		self.uEp[ply] = self.ep
		self.uHalf[ply] = self.halfmove
		self.uH1[ply] = self.h1
		self.uH2[ply] = self.h2
		if self.ep ~= 0 then
			local f = (self.ep - 2) % 10
			self.h1 = bxor(self.h1, Z_EP1[f])
			self.h2 = bxor(self.h2, Z_EP2[f])
			self.ep = 0
		end
		self.side = -self.side
		self.h1 = bxor(self.h1, Z_SIDE1)
		self.h2 = bxor(self.h2, Z_SIDE2)
		self.posH1[ply] = self.h1
		self.posH2[ply] = self.h2
	end

	function Board:undoNull()
		local ply = self.ply
		self.ply = ply - 1
		self.side = -self.side
		self.ep = self.uEp[ply]
		self.h1 = self.uH1[ply]
		self.h2 = self.uH2[ply]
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

	function Board:applyUciFast(uci)
		if type(uci) ~= "string" or #uci < 4 then return false end
		local fromSq = PureChess.algToSq(string.sub(uci, 1, 2))
		local toSq = PureChess.algToSq(string.sub(uci, 3, 4))
		if not fromSq or not toSq then return false end
		local pc = self.board[fromSq]
		if pc == EMPTY or pc == OFF or (pc > 0) ~= (self.side > 0) then
			return false
		end
		local pt = abs(pc)
		local promoCh = string.lower(string.sub(uci, 5, 5))
		local promo = (promoCh ~= "") and (CHAR_TO_PIECE[promoCh] or 0) or 0
		local flag = F_NONE
		if pt == KING and abs(toSq - fromSq) == 2 then
			flag = (toSq > fromSq) and F_OO or F_OOO
		elseif pt == PAWN then
			if abs(toSq - fromSq) == 20 then
				flag = F_DOUBLE
			elseif toSq == self.ep and self.ep ~= 0 then
				flag = F_EP
			end
		end
		self:makeMove(encodeMove(fromSq, toSq, promo, flag))
		return true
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

	function Board:hasNonPawnMaterial()
		local b = self.board
		local side = self.side
		for i = 1, 64 do
			local pc = b[SQUARES[i]]
			if pc ~= 0 and (pc > 0) == (side > 0) then
				local pt = abs(pc)
				if pt >= KNIGHT and pt <= QUEEN then
					return true
				end
			end
		end
		return false
	end

	-- Fixed-size Transposition Table (32,768 slots)
	local TT_SIZE = 32768
	local TT_MASK = TT_SIZE - 1
	local ttH1 = table.create(TT_SIZE, -1)
	local ttH2 = table.create(TT_SIZE, 0)
	local ttDepth = table.create(TT_SIZE, -1)
	local ttScore = table.create(TT_SIZE, 0)
	local ttFlag = table.create(TT_SIZE, 0) -- 1=EXACT, 2=LOWER, 3=UPPER
	local ttMove = table.create(TT_SIZE, 0)

	function PureChess.clearTT()
		for i = 1, TT_SIZE do
			ttH1[i] = -1
		end
	end

	local function fen4(fen)
		local p = string.split(fen, " ")
		return (p[1] or "") .. " " .. (p[2] or "w") .. " " .. (p[3] or "-") .. " " .. (p[4] or "-")
	end

	function PureChess.search(fen, maxDepth, timeBudget, cancelFn, recentUcis)
		local t0 = os.clock()
		local board = PureChess.new(fen)

		-- Opening book instant lookup
		local bookList = BOOK[fen4(fen)]
		if bookList and #bookList > 0 then
			local pick = bookList[math.random(1, #bookList)]
			local bm = board:moveFromUci(pick)
			if bm then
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
		end

		-- Precompute reversible game-history hashes so won endgames avoid 3-fold draws
		local histH1, histH2 = {}, {}
		local histCount = 0
		if type(recentUcis) == "table" then
			if type(recentUcis.h1) == "table" and type(recentUcis.h2) == "table" then
				for i = 1, #recentUcis.h1 do
					histCount += 1
					histH1[histCount] = recentUcis.h1[i]
					histH2[histCount] = recentUcis.h2[i]
				end
			elseif #recentUcis > 0 and board.halfmove > 0 then
				local hb = PureChess.new()
				local okReplay = true
				for i = 1, #recentUcis do
					if not hb:applyUciFast(recentUcis[i]) then
						okReplay = false
						break
					end
				end
				if okReplay and hb.h1 == board.h1 and hb.h2 == board.h2 then
					local startP = math.max(0, hb.ply - hb.halfmove)
					for p = startP, hb.ply - 1 do
						histCount += 1
						histH1[histCount] = hb.posH1[p]
						histH2[histCount] = hb.posH2[p]
					end
				end
			end
		end

		local deadline = t0 + (timeBudget or 0.55)
		local maxD = math.clamp(maxDepth or 6, 1, 10)
		local nodes = 0
		local aborted = false
		local lastYield = t0
		local killers1 = table.create(64, 0)
		local killers2 = table.create(64, 0)
		local history = {}
		local iterBestMove = 0
		local iterBestScore = -INF

		local function checkStop()
			if cancelFn and cancelFn() then
				aborted = true
				return true
			end
			local now = os.clock()
			if now >= deadline then
				aborted = true
				return true
			end
			if now - lastYield >= 0.012 then
				lastYield = now
				task.wait()
				if cancelFn and cancelFn() then
					aborted = true
					return true
				end
				if os.clock() >= deadline then
					aborted = true
					return true
				end
			end
			return false
		end

		local function scoreMove(m, ttM, ply)
			if m == ttM then return 10000000 end
			local toSq = extract(m, 7, 7)
			local promo = extract(m, 14, 3)
			local flag = extract(m, 17, 3)
			local cap = board.board[toSq]
			if cap ~= EMPTY or flag == F_EP then
				local victim = (flag == F_EP) and PAWN or abs(cap)
				local attacker = abs(board.board[band(m, 127)])
				return 1000000 + MVV_VAL[victim] * 10 - attacker
			end
			if promo ~= 0 then
				return 900000 + MVV_VAL[promo]
			end
			if m == killers1[ply] then return 800000 end
			if m == killers2[ply] then return 750000 end
			return history[band(m, 16383)] or 0
		end

		local function pickBest(moves, scores, startIdx, count)
			local bestI = startIdx
			local bestS = scores[startIdx]
			for j = startIdx + 1, count do
				if scores[j] > bestS then
					bestS = scores[j]
					bestI = j
				end
			end
			if bestI ~= startIdx then
				moves[startIdx], moves[bestI] = moves[bestI], moves[startIdx]
				scores[startIdx], scores[bestI] = scores[bestI], scores[startIdx]
			end
			return moves[startIdx]
		end

		local function qsearch(alpha, beta, ply)
			nodes += 1
			if band(nodes, 511) == 0 and checkStop() then
				return 0
			end
			if ply >= 60 then
				return board:evaluate()
			end
			local inChk = board:inCheck()
			if not inChk then
				local standPat = board:evaluate()
				if standPat >= beta then
					return beta
				end
				if standPat > alpha then
					alpha = standPat
				end
			end

			local moves = {}
			local cnt = board:genPseudo(moves, not inChk)
			if cnt == 0 then
				return inChk and (-MATE + ply) or alpha
			end
			local scores = table.create(cnt, 0)
			for i = 1, cnt do
				scores[i] = scoreMove(moves[i], 0, ply)
			end

			local side = board.side
			local legalCount = 0
			for i = 1, cnt do
				local m = pickBest(moves, scores, i, cnt)
				board:makeMove(m)
				if not board:isAttacked(board.kingSq[side], -side) then
					legalCount += 1
					local sc = -qsearch(-beta, -alpha, ply + 1)
					board:undoMove()
					if aborted then return 0 end
					if sc >= beta then return beta end
					if sc > alpha then alpha = sc end
				else
					board:undoMove()
				end
			end
			if inChk and legalCount == 0 then
				return -MATE + ply
			end
			return alpha
		end

		local function isRepetition()
			local curPly = board.ply
			local limit = math.max(0, curPly - board.halfmove)
			local ch1, ch2 = board.h1, board.h2
			for p = curPly - 2, limit, -2 do
				if board.posH1[p] == ch1 and board.posH2[p] == ch2 then
					return true
				end
			end
			if histCount > 0 then
				for i = 1, histCount do
					if histH1[i] == ch1 and histH2[i] == ch2 then
						return true
					end
				end
			end
			return false
		end

		local function negamax(depth, alpha, beta, ply, allowNull)
			nodes += 1
			if band(nodes, 511) == 0 and checkStop() then
				return 0
			end
			if ply >= 60 then
				return board:evaluate()
			end
			if ply > 0 and (board.halfmove >= 100 or isRepetition()) then
				return 0
			end

			local inChk = board:inCheck()
			if inChk then
				depth += 1
			end
			if depth <= 0 then
				return qsearch(alpha, beta, ply)
			end

			local origAlpha = alpha
			local slot = band(board.h1, TT_MASK) + 1
			local ttM = 0
			if ttH1[slot] == board.h1 and ttH2[slot] == board.h2 then
				ttM = ttMove[slot]
				if ply > 0 and ttDepth[slot] >= depth then
					local sc = ttScore[slot]
					if sc > MATE - 200 then sc -= ply
					elseif sc < -MATE + 200 then sc += ply end
					local fl = ttFlag[slot]
					if fl == 1 then return sc
					elseif fl == 2 and sc > alpha then alpha = sc
					elseif fl == 3 and sc < beta then beta = sc end
					if alpha >= beta then return sc end
				end
			end

			-- Null-Move Pruning
			if allowNull and not inChk and depth >= 3 and ply > 0 and board:hasNonPawnMaterial() then
				board:makeNull()
				local nullScore = -negamax(depth - 3, -beta, -beta + 1, ply + 1, false)
				board:undoNull()
				if aborted then return 0 end
				if nullScore >= beta then
					return beta
				end
			end

			local moves = {}
			local cnt = board:genPseudo(moves, false)
			local scores = table.create(cnt, 0)
			for i = 1, cnt do
				scores[i] = scoreMove(moves[i], ttM, ply)
			end

			local side = board.side
			local bestMove = 0
			local bestScore = -INF
			local legalCount = 0

			for i = 1, cnt do
				local m = pickBest(moves, scores, i, cnt)
				local toSq = extract(m, 7, 7)
				local isQuiet = (board.board[toSq] == EMPTY) and (extract(m, 14, 3) == 0) and (extract(m, 17, 3) ~= F_EP)

				board:makeMove(m)
				if not board:isAttacked(board.kingSq[side], -side) then
					legalCount += 1
					local sc
					if legalCount == 1 then
						sc = -negamax(depth - 1, -beta, -alpha, ply + 1, true)
					else
						-- Late Move Reduction + PVS
						local reduction = (depth >= 3 and legalCount >= 4 and isQuiet and not inChk and not board:inCheck()) and 1 or 0
						sc = -negamax(depth - 1 - reduction, -alpha - 1, -alpha, ply + 1, true)
						if sc > alpha and reduction > 0 and not aborted then
							sc = -negamax(depth - 1, -alpha - 1, -alpha, ply + 1, true)
						end
						if sc > alpha and sc < beta and not aborted then
							sc = -negamax(depth - 1, -beta, -alpha, ply + 1, true)
						end
					end
					board:undoMove()
					if aborted then return 0 end

					if sc > bestScore then
						bestScore = sc
						bestMove = m
						if ply == 0 then
							iterBestMove = m
							iterBestScore = sc
						end
					end
					if sc > alpha then
						alpha = sc
						if alpha >= beta then
							if isQuiet then
								killers2[ply] = killers1[ply]
								killers1[ply] = m
								local hk = band(m, 16383)
								history[hk] = math.min((history[hk] or 0) + depth * depth, 500000)
							end
							break
						end
					end
				else
					board:undoMove()
				end
			end

			if legalCount == 0 then
				return inChk and (-MATE + ply) or 0
			end

			if not aborted then
				local storeScore = bestScore
				if storeScore > MATE - 200 then storeScore += ply
				elseif storeScore < -MATE + 200 then storeScore -= ply end
				local fl = (bestScore <= origAlpha) and 3 or ((bestScore >= beta) and 2 or 1)
				ttH1[slot] = board.h1
				ttH2[slot] = board.h2
				ttDepth[slot] = depth
				ttScore[slot] = storeScore
				ttFlag[slot] = fl
				ttMove[slot] = bestMove
			end

			return bestScore
		end

		local function extractPv(maxLen)
			local pv = {}
			local seen = {}
			local pushed = 0
			for _ = 1, maxLen do
				local slot = band(board.h1, TT_MASK) + 1
				if ttH1[slot] ~= board.h1 or ttH2[slot] ~= board.h2 then break end
				local m = ttMove[slot]
				if m == 0 then break end
				local sig = tostring(board.h1) .. ":" .. tostring(board.h2)
				if seen[sig] then break end
				seen[sig] = true
				local valid = false
				for _, lm in ipairs(board:legalMoves()) do
					if lm == m then valid = true; break end
				end
				if not valid then break end
				pv[#pv + 1] = PureChess.moveToUci(m)
				board:makeMove(m)
				pushed += 1
			end
			for _ = 1, pushed do
				board:undoMove()
			end
			return pv
		end

		local legalRoot = board:legalMoves()
		if #legalRoot == 0 then
			return nil
		end

		local bestMove = legalRoot[1]
		local bestScore = 0
		local reachedDepth = 1

		-- Only 1 legal move? Still evaluate quickly at depth 2 for eval bar, then return
		local targetDepth = (#legalRoot == 1) and math.min(2, maxD) or maxD

		for d = 1, targetDepth do
			iterBestMove = 0
			iterBestScore = -INF
			local sc = negamax(d, -INF, INF, 0, true)
			if aborted then
				if iterBestMove ~= 0 then
					bestMove = iterBestMove
					bestScore = iterBestScore
				end
				break
			end
			if iterBestMove ~= 0 then
				bestMove = iterBestMove
			else
				local slot = band(board.h1, TT_MASK) + 1
				if ttH1[slot] == board.h1 and ttH2[slot] == board.h2 and ttMove[slot] ~= 0 then
					bestMove = ttMove[slot]
				end
			end
			bestScore = sc
			reachedDepth = d
			if abs(bestScore) > MATE - 200 then
				break
			end
			if os.clock() >= deadline then
				break
			end
		end

		local pv = extractPv(6)
		local bestUci = PureChess.moveToUci(bestMove)
		if pv[1] ~= bestUci then
			pv = { bestUci }
		end

		-- Convert score to White's perspective
		local whiteScore = bestScore * board.side
		local mateVal = nil
		if abs(whiteScore) > MATE - 200 then
			local pliesToMate = MATE - abs(whiteScore)
			local movesToMate = math.max(1, math.ceil(pliesToMate / 2))
			mateVal = (whiteScore > 0) and movesToMate or -movesToMate
		end

		return {
			best = bestUci,
			ponder = pv[2],
			evalCp = whiteScore,
			mate = mateVal,
			depth = reachedDepth,
			nodes = nodes,
			ms = math.floor((os.clock() - t0) * 1000),
			pv = pv,
			san = board:moveToSan(bestMove),
			source = "Luau",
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
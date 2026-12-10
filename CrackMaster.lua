--!strict
--============================================================
-- ChessHelper v3 — Combined Roblox script
-- Merges: original ChessHelper + GUI + human presets + eval bar
--         + PV-chain rendering + move grading + persistence
--============================================================
local Players        = game:GetService("Players")
local RS             = game:GetService("ReplicatedStorage")
local RunService     = game:GetService("RunService")
local TweenService   = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local DataStoreService = game:GetService("DataStoreService")
local ENV            = (getgenv and getgenv()) or _G

--============================================================
-- CONFIG
--============================================================
local DEFAULT_CFG = {
    QUICK         = 0.15,
    ROUNDS        = { { 99, 0.015 }, { 8, 0.1 }, { 3, 0.6 } },
    DEPTH         = 14,
    NEAR          = 60,
    GREAT_GAP     = 150,
    BRILLIANT_GAP = 30,
    WINNING       = 400,
    LOSING        = -150,
    SAC           = 2,
    PONDER        = true,
    POLL          = 0.15,
    YIELD         = 0.03,
    MULTI         = 3,
}
local CFG = table.clone(DEFAULT_CFG)

local VAL = { [0]=0, 1, 3, 3, 5, 9, 0 }
local PROMO = { 5, 4, 3, 2 }
local PROMO_LETTER = { [4]="R", [3]="B", [2]="N" }
local NONE = { false }

local COLORS = {
    best      = { Color3.fromRGB(150, 188,  75), "1"  },
    great     = { Color3.fromRGB( 92, 139, 176), "!"  },
    brilliant = { Color3.fromRGB( 27, 172, 166), "!!" },
}

--============================================================
-- SETTINGS  (persisted)
--============================================================
local DEFAULT_SETTINGS = {
    engineMode = "cloud", depth = 18, autoRun = true, autoMove = true,
    silentMode = false, streamerMode = false,
    humanMode = false, humanPreset = "master",
    showEvalBar = true, showPVArrows = false, pvDepth = 3,
    moveGrading = false, gradeDepth = 12,
    visualType = "arrow", highlightColor = "#00eeff",
    highlightPersist = true, visualDuration = 0.6,
    autoQueue = false, openingBook = true,
    PONDER = true,
}
local settings = table.clone(DEFAULT_SETTINGS)

local SaveStore
pcall(function()
    SaveStore = DataStoreService:GetDataStore("ChessHelperSettings_v3")
end)

local function saveKey(k) pcall(function() if SaveStore then SaveStore:SetAsync("s_"..k, settings[k]) end end) end
local function loadAll()
    for k in pairs(DEFAULT_SETTINGS) do
        pcall(function()
            if SaveStore then
                local v = SaveStore:GetAsync("s_"..k)
                if v ~= nil then settings[k] = v end
            end
        end)
    end
end
loadAll()

--============================================================
-- HUMAN PRESETS
--============================================================
local HUMAN_PRESETS = {
    beginner     = { targetTop1=0.16, maxCritLoss=550, tankScale=0.35, minDepthAdj=-6 },
    novice       = { targetTop1=0.21, maxCritLoss=420, tankScale=0.45, minDepthAdj=-5 },
    casual       = { targetTop1=0.26, maxCritLoss=310, tankScale=0.55, minDepthAdj=-4 },
    intermediate = { targetTop1=0.31, maxCritLoss=250, tankScale=0.62, minDepthAdj=-3 },
    club         = { targetTop1=0.35, maxCritLoss=200, tankScale=0.70, minDepthAdj=-2 },
    expert       = { targetTop1=0.41, maxCritLoss=145, tankScale=0.85, minDepthAdj=-1 },
    master       = { targetTop1=0.45, maxCritLoss= 95, tankScale=1.00, minDepthAdj= 0 },
    hikaru       = { targetTop1=0.52, maxCritLoss= 65, tankScale=1.15, minDepthAdj= 1 },
    gm           = { targetTop1=0.64, maxCritLoss= 40, tankScale=1.20, minDepthAdj= 3 },
    stealth      = { targetTop1=0.76, maxCritLoss=  0, tankScale=1.10, minDepthAdj= 4 },
}
local function getPreset() return HUMAN_PRESETS[settings.humanPreset] or HUMAN_PRESETS.master end

--============================================================
-- HELPERS
--============================================================
local function make(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end
local function labelOf(a)
    if a.mate then return "M" .. a.mate end
    local base = COLORS[a.kind][2]
    if a.p and PROMO_LETTER[a.p] then return base .. "=" .. PROMO_LETTER[a.p] end
    return base
end
local function isPromoRank(i) return i > 56 or i < 9 end

--============================================================
-- BOARD HELPERS
--============================================================
local function inferCastle(b)
    local c = 0
    if b[5] == 6 then
        if b[8] == 4 then c = c + 1 end
        if b[1] == 4 then c = c + 2 end
    end
    if b[61] == -6 then
        if b[64] == -4 then c = c + 4 end
        if b[57] == -4 then c = c + 8 end
    end
    return c
end
local function inferEP(s)
    local l = s.last
    if l and l.from and l.to and math.abs(l.to - l.from) == 16
        and math.abs(s.board[l.to] or 0) == 1 then
        return (l.from + l.to) // 2
    end
end
local function after(b, f, t, promo)
    local n = table.clone(b)
    local p = n[f]
    local sign = p > 0 and 1 or -1
    local kind = math.abs(p)
    if kind == 1 and (t - f) % 8 ~= 0 and (n[t] or 0) == 0 then
        n[t - 8 * sign] = 0
    elseif kind == 6 and math.abs(t - f) == 2 then
        local rf = (t > f) and f + 3 or f - 4
        local rt = (t > f) and f + 1 or f - 1
        n[rt], n[rf] = n[rf], 0
    end
    n[t], n[f] = p, 0
    if kind == 1 and isPromoRank(t) then n[t] = (promo or 5) * sign end
    return n
end
local function sameBoard(a, b)
    for i = 1, 64 do if (a[i] or 0) ~= (b[i] or 0) then return false end end
    return true
end

--============================================================
-- LIFECYCLE
--============================================================
local Helper = { alive = true, layer = nil, folder = nil, api = nil }
function Helper:destroy()
    self.alive = false
    if self.layer  and self.layer.Parent  then self.layer:Destroy()  end
    if self.folder and self.folder.Parent then self.folder:Destroy() end
    self.layer, self.folder = nil, nil
end
if ENV.__ChessHelperStop then pcall(ENV.__ChessHelperStop) end
ENV.__ChessHelperStop = function() Helper:destroy() end

--============================================================
-- 2D RENDERER
--============================================================
local function point(i, flip)
    local x, y = (i - 1) % 8, (i - 1) // 8
    if flip then x = 7 - x else y = 7 - y end
    return Vector2.new((x + 0.5) / 8, (y + 0.5) / 8)
end
local function getLayer(lp)
    if Helper.layer and Helper.layer.Parent then return Helper.layer end
    local b = lp.PlayerGui:FindFirstChild("Board2D")
    local sq = b and b:FindFirstChild("Squares", true)
    if not sq then return end
    Helper.layer = make("Frame", {
        BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 9,
    }, sq)
    return Helper.layer
end
local function drawArrow2D(l, a, flip)
    local c = COLORS[a.kind]
    local p0, p1 = point(a.f, flip), point(a.t, flip)
    local d = p1 - p0
    local mag = d.Magnitude
    local body = math.max(0, mag - 0.045)
    local mid = p0 + d.Unit * (body / 2)
    local tip = p0 + d.Unit * (mag - 0.025)
    local rot = math.deg(math.atan2(d.Y, d.X))
    local shaft = make("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(mid.X, mid.Y),
        Size = UDim2.new(body, 0, 0.024, 0),
        Rotation = rot,
        BackgroundColor3 = c[1],
        BackgroundTransparency = 0.25,
        BorderSizePixel = 0, ZIndex = 9,
    }, l)
    make("UICorner", { CornerRadius = UDim.new(1, 0) }, shaft)
    make("TextLabel", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(tip.X, tip.Y),
        Size = UDim2.fromScale(0.075, 0.075),
        Rotation = rot + 90, BackgroundTransparency = 1,
        TextScaled = true, Text = utf8.char(9650),
        TextColor3 = c[1], TextTransparency = 0.25, ZIndex = 9,
    }, l)
    local badge = make("TextLabel", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(p1.X + 0.05, p1.Y - 0.05),
        Size = UDim2.fromScale(0.07, 0.07),
        BackgroundColor3 = c[1], BorderSizePixel = 0,
        TextScaled = true, Font = Enum.Font.GothamBold,
        Text = labelOf(a), TextColor3 = Color3.new(1, 1, 1), ZIndex = 10,
    }, l)
    make("UICorner", { CornerRadius = UDim.new(1, 0) }, badge)
end
local function draw2(list, flip, lp, pvList)
    local l = getLayer(lp)
    if not l then return end
    l:ClearAllChildren()
    if pvList and settings.showPVArrows then
        for i, line in ipairs(pvList) do
            local alpha = 1 - (i - 1) * 0.25
            if alpha <= 0 then break end
            for _, a in ipairs(line) do
                drawArrow2D(l, a, flip)
            end
        end
    end
    if list then
        for _, a in ipairs(list) do drawArrow2D(l, a, flip) end
    end
end

--============================================================
-- 3D RENDERER
--============================================================
local function tableInfo(id)
    local root = workspace:FindFirstChild("ChessTables")
    if not root then return end
    for _, m in ipairs(root:GetChildren()) do
        if m:GetAttribute("TableId") == id then
            local board = m:FindFirstChild("Board")
            if not board then return end
            local surface = board.Size.Y / 2 + 0.02
            local sqs = m:FindFirstChild("Squares")
            local p = sqs and sqs:FindFirstChildWhichIsA("BasePart")
            if p then
                surface = board.CFrame:PointToObjectSpace(
                    p.Position + p.CFrame.UpVector * p.Size.Y / 2).Y + 0.002
            end
            return board, m:GetAttribute("SquareSize") or 0.375, surface
        end
    end
end
local function draw3(list, s)
    if not (Helper.folder and Helper.folder.Parent) then
        if not list then return end
        Helper.folder = make("Folder", { Name = "ChessHelper" }, workspace)
    end
    Helper.folder:ClearAllChildren()
    if not (list and s) then return end
    local board, sq, surface = tableInfo(s.id)
    if not board then return end
    local up = board.CFrame.UpVector
    local function at(i)
        return (board.CFrame * CFrame.new(
            ((i - 1) % 8 + 1 - 4.5) * sq, surface,
            -((i - 1) // 8 + 1 - 4.5) * sq)).Position + up * 0.02
    end
    for _, a in ipairs(list) do
        local c = COLORS[a.kind]
        local p0, p1 = at(a.f), at(a.t)
        local dir  = (p1 - p0).Unit
        local side = dir:Cross(up).Unit
        local hl, hw = sq * 0.42, sq * 0.5
        local body  = math.max(0.01, (p1 - p0).Magnitude - hl - sq * 0.12)
        local start = p0 + dir * (sq * 0.12)
        local model = make("Model", {}, Helper.folder)
        make("Highlight", {
            FillColor = c[1], FillTransparency = 0.15, OutlineTransparency = 1,
            DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, Adornee = model,
        }, model)
        local function part(class, size, cf)
            return make(class, {
                Anchored = true, CanCollide = false, CanQuery = false,
                CanTouch = false, CastShadow = false,
                Material = Enum.Material.SmoothPlastic,
                Color = c[1], Size = size, CFrame = cf,
            }, model)
        end
        local shaft = part("Part", Vector3.new(sq * 0.17, 0.008, body),
            CFrame.lookAt(start + dir * (body / 2), start + dir * body, up))
        local headC = start + dir * body + dir * (hl / 2)
        part("WedgePart", Vector3.new(0.008, hw / 2, hl),
            CFrame.fromMatrix(headC - side * (hw / 4), up,  -side, -dir))
        part("WedgePart", Vector3.new(0.008, hw / 2, hl),
            CFrame.fromMatrix(headC + side * (hw / 4), -up,  side, -dir))
        local tag = make("BillboardGui", {
            Size = UDim2.fromOffset(30, 26), AlwaysOnTop = true,
            Adornee = shaft, StudsOffsetWorldSpace = Vector3.new(0, 0.3, 0),
        }, shaft)
        local text = make("TextLabel", {
            Size = UDim2.fromScale(1, 1), BackgroundColor3 = c[1],
            TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold,
            TextSize = 15, Text = labelOf(a),
        }, tag)
        make("UICorner", { CornerRadius = UDim.new(1, 0) }, text)
    end
end
local function draw(list, s, lp, pvList)
    if not Helper.alive then return end
    local b = lp.PlayerGui:FindFirstChild("Board2D")
    local two = b and b.Enabled
    draw2(two and list or nil, s and s.color == -1, lp, two and pvList or nil)
    draw3(not two and list or nil, s)
end

--============================================================
-- MODULE DISCOVERY
--============================================================
local function findModule(name)
    for _, root in ipairs({ RS, game }) do
        for _, d in ipairs(root:GetDescendants()) do
            if d.Name == name and d:IsA("ModuleScript") then return d end
        end
    end
end

--============================================================
-- ANALYSIS ENGINE
--============================================================
local RE, book
local nps = 30000
local lastYield = os.clock()
local Cancel = { _stale = false }
function Cancel:reset()  self._stale = false end
function Cancel:request() self._stale = true  end
function Cancel:check()   if self._stale then error({ stale = true }, 0) end end

local function makeSlice(cur, api)
    return function()
        if os.clock() - lastYield > CFG.YIELD then
            task.wait()
            lastYield = os.clock()
            local c = api:Invoke("state")
            if not (c and c.id == cur.id and (c.ply or 0) == (cur.ply or 0)) then
                error({ stale = true }, 0)
            end
            Cancel:check()
        end
    end
end
local function think(sec, cur, api)
    local t0 = os.clock()
    local raw, sc, _, nodes = RE.search(
        math.max(300, sec * nps / 2), CFG.DEPTH, nil, makeSlice(cur, api))
    local dt = os.clock() - t0
    if dt > 0.05 and nodes and nodes > 0 then
        nps = nps * 0.6 + (nodes / dt) * 0.4
    end
    return raw, sc
end
local function score(m, sec, cur, api)
    RE.play(m)
    local _, sc = think(sec, cur, api)
    RE.takeBack(m)
    return -sc
end
local function generateMoves(tgt, real, api)
    local filter = real and tgt.turn == tgt.color
    local list = {}
    for from = 1, 64 do
        local pc = tgt.board[from] or 0
        if pc * tgt.turn > 0 then
            for to = 1, 64 do
                local promos = (math.abs(pc) == 1 and isPromoRank(to)) and PROMO or NONE
                for _, p in ipairs(promos) do
                    local m = RE.find(from, to, p)
                    local ok = true
                    if filter then
                        ok = false
                        local tgts = api:Invoke("targets", from)
                        if type(tgts) == "table" then
                            for _, sq in ipairs(tgts) do
                                if sq == to then ok = true break end
                            end
                        end
                    end
                    if m and ok then
                        list[#list + 1] = { m = m, f = from, t = to, p = p or nil, r = 0, s = -1e9 }
                    end
                end
            end
        end
    end
    return list
end
local function detectSacrifice(s, c)
    local pv = VAL[math.abs(s.board[c.f])]
    if pv < 3 then return false end
    local gain = VAL[math.abs(s.board[c.t] or 0)]
    RE.play(c.m)
    local loss = 0
    for o = 1, 64 do
        if (s.board[o] or 0) * s.turn < 0 then
            local r = RE.find(o, c.t)
            if r then
                RE.play(r)
                local back = 0
                for q = 1, 64 do
                    if (s.board[q] or 0) * s.turn > 0 and RE.find(q, c.t) then
                        back = VAL[math.abs(s.board[o])]
                        break
                    end
                end
                RE.takeBack(r)
                loss = math.max(loss, pv - back)
                if loss - gain >= CFG.SAC then break end
            end
        end
    end
    RE.takeBack(c.m)
    return loss - gain >= CFG.SAC
end
local function classifyMove(s, top, c, i, list)
    if top.s - c.s > CFG.NEAR then return nil end
    local kind = "best"
    local gap = top.s - c.s
    if c.s >= CFG.LOSING and top.s <= CFG.WINNING
        and gap <= CFG.BRILLIANT_GAP and detectSacrifice(s, c) then
        kind = "brilliant"
    elseif i == 1 and list[2] and gap >= CFG.GREAT_GAP then
        kind = "great"
    end
    return {
        f = c.f, t = c.t, p = c.p, kind = kind,
        mate = c.s > 29800 and math.ceil((30001 - c.s) / 2) or nil,
    }
end
local function classify(s, list)
    local out, top = {}, list[1]
    for i = 1, math.min(CFG.MULTI, #list) do
        local a = classifyMove(s, top, list[i], i, list)
        if a then out[#out + 1] = a end
    end
    return out
end
local function byScore(a, b)
    if a.r ~= b.r then return a.r > b.r end
    return a.s > b.s
end
local function tryBook(tgt, list, emit, cur, api)
    if not (book and (tgt.ply or 0) < 26) then return nil end
    local picks = {}
    for _, c in ipairs(list) do
        if book.has(after(tgt.board, c.f, c.t, c.p), -tgt.turn) then
            picks[#picks + 1] = c
        end
    end
    if #picks == 0 then return nil end
    if #picks > 3 then
        for _, c in ipairs(picks) do c.s = score(c.m, CFG.ROUNDS[1][2], cur, api) end
        table.sort(picks, function(a, b) return a.s > b.s end)
    end
    local out = {}
    for i = 1, math.min(CFG.MULTI, #picks) do
        out[i] = { f = picks[i].f, t = picks[i].t, p = picks[i].p, kind = "best" }
    end
    emit(out)
    return out
end

local cur

local function show(list, pvList)
    local c = Helper.api:Invoke("state")
    if c and c.id == cur.id and (c.ply or 0) == (cur.ply or 0) then
        draw(list, cur, Players.LocalPlayer, pvList)
    end
end

--============================================================
-- HUMAN-AWARE MOVE PICKING
--============================================================
local function humanPick(candidates)
    if not settings.humanMode or not candidates or #candidates == 0 then
        return candidates and candidates[1] or nil
    end
    local p = getPreset()
    if math.random() < p.targetTop1 then return candidates[1] end
    local n = math.min(3, #candidates)
    if n < 2 then return candidates[1] end
    local best = candidates[1].s
    local pool = {}
    for i = 1, n do
        if best - candidates[i].s <= p.maxCritLoss then pool[#pool + 1] = candidates[i] end
    end
    if #pool == 0 then return candidates[1] end
    return pool[math.random(1, #pool)]
end
local function autoMoveDelay()
    if not settings.humanMode then return 0 end
    local p = getPreset()
    return (0.4 + math.random() * 1.2) * p.tankScale
end

--============================================================
-- MOVE GRADING
--============================================================
local Grader = { queue = {}, active = false }
function Grader:grade(tgt, move, cb)
    self.queue[#self.queue + 1] = { tgt = tgt, move = move, cb = cb }
    if not self.active then self:run() end
end
function Grader:run()
    self.active = true
    task.spawn(function()
        while #self.queue > 0 do
            local job = table.remove(self.queue, 1)
            local ok, err = pcall(function()
                RE.setBoard(job.tgt.board, job.tgt.turn,
                    inferCastle(job.tgt.board), inferEP(job.tgt))
                local top = nil
                for f = 1, 64 do
                    local pc = job.tgt.board[f] or 0
                    if pc * job.tgt.turn > 0 then
                        for t = 1, 64 do
                            local m = RE.find(f, t)
                            if m then
                                RE.play(m)
                                local _, s = think(0.15, job.tgt, Helper.api)
                                RE.takeBack(m)
                                if not top or -s > top.s then top = { s = -s, f = f, t = t } end
                            end
                        end
                    end
                end
                if top and job.move then
                    local loss = top.s - (job.move.s or top.s)
                    local label = loss <= 20 and "Best"
                        or loss <= 80 and "Good"
                        or loss <= 200 and "Inaccuracy"
                        or loss <= 400 and "Mistake"
                        or "Blunder"
                    if job.cb then job.cb(label, loss) end
                end
            end)
            if not ok and not (type(err) == "table" and err.stale) then
                warn("[ChessHelper] grade: " .. tostring(err))
            end
        end
        self.active = false
    end)
end

--============================================================
-- PONDER STATE MACHINE
--============================================================
local Ponder = { _data = nil }
function Ponder:clear() self._data = nil end
function Ponder:set(p) self._data = p end
function Ponder:tryHit(s, api)
    local p = self._data
    if not (p and p.done and p.turn == s.turn and sameBoard(p.board, s.board)) then
        return nil
    end
    local hit = {}
    for _, a in ipairs(p.out or {}) do
        local ok = true
        local tgts = api:Invoke("targets", a.f)
        if type(tgts) == "table" then
            ok = false
            for _, sq in ipairs(tgts) do if sq == a.t then ok = true break end end
        end
        if ok then hit[#hit + 1] = a end
    end
    if #hit > 0 then self:clear() return hit end
    self:clear()
    return nil
end

--============================================================
-- MAIN ANALYSIS
--============================================================
local function analyse(tgt, emit, real)
    RE.setBoard(tgt.board, tgt.turn, inferCastle(tgt.board), inferEP(tgt))
    lastYield = os.clock()
    Cancel:reset()
    local list = generateMoves(tgt, real, Helper.api)
    if #list == 0 then return end
    if settings.openingBook then
        local b = tryBook(tgt, list, emit, cur, Helper.api)
        if b then return b end
    end
    local raw = think(CFG.QUICK, cur, Helper.api)
    if raw and raw ~= 0 then
        local f, t, p = RE.squares(raw)
        for _, c in ipairs(list) do
            if c.f == f and c.t == t and c.p == p then
                emit({ { f = f, t = t, p = p, kind = "best" } })
                break
            end
        end
    end
    local out, pv
    for r, rd in ipairs(CFG.ROUNDS) do
        Cancel:check()
        for i = 1, math.min(rd[1], #list) do
            list[i].s = score(list[i].m, rd[2], cur, Helper.api)
            list[i].r = r
        end
        table.sort(list, byScore)
        out = classify(tgt, list)
        pv = {}
        for i = 1, math.min(settings.pvDepth, #list) do
            local c = list[i]
            pv[i] = { { f = c.f, t = c.t, p = c.p, kind = "best" } }
        end
        emit(out, pv)
    end
    return out, pv
end

--============================================================
-- GUI  (Roblox port of the Tampermonkey panel layout)
--============================================================
local UI = {
    bg     = Color3.fromRGB(15, 19, 24),
    card   = Color3.fromRGB(22, 27, 34),
    border = Color3.fromRGB(48, 54, 61),
    text   = Color3.fromRGB(240, 246, 252),
    muted  = Color3.fromRGB(139, 148, 158),
    accent = Color3.fromRGB(46, 160, 67),
}

local GUI = {}
GUI.__index = GUI

function GUI.new()
    local self = setmetatable({}, GUI)
    self.tab = "engine"
    self.collapsed = false
    local lp = Players.LocalPlayer
    local pg = lp:WaitForChild("PlayerGui")
    self.gui = Instance.new("ScreenGui")
    self.gui.Name = "ChessHelperUI"
    self.gui.ResetOnSpawn = false
    self.gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    self.gui.DisplayOrder = 999
    self.gui.Parent = pg
    self:build()
    return self
end

function GUI:_frame(parent, props)
    local f = Instance.new("Frame")
    f.BackgroundColor3 = UI.card
    f.BorderSizePixel = 0
    f.Parent = parent
    for k, v in pairs(props or {}) do f[k] = v end
    local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 8); c.Parent = f
    local s = Instance.new("UIStroke"); s.Color = UI.border; s.Thickness = 1; s.Parent = f
    return f
end

function GUI:_label(parent, text, size, color)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.Size = UDim2.fromScale(1, 0)
    l.AutomaticSize = Enum.AutomaticSize.Y
    l.Font = Enum.Font.Gotham
    l.TextSize = size or 13
    l.TextColor3 = color or UI.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Text = text
    l.Parent = parent
    return l
end

function GUI:_toggle(parent, key, labelText)
    local row = self:_frame(parent, { Size = UDim2.new(1, 0, 0, 32), BackgroundTransparency = 1 })
    row.UIStroke.Transparency = 1
    local lbl = self:_label(row, labelText)
    lbl.Size = UDim2.new(1, -50, 1, 0)
    lbl.Position = UDim2.fromOffset(0, 0)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.fromOffset(40, 22)
    btn.Position = UDim2.new(1, -40, 0.5, -11)
    btn.BackgroundColor3 = settings[key] and UI.accent or UI.muted
    btn.Text = ""
    btn.Parent = row
    local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(1, 0); c.Parent = btn
    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(16, 16)
    knob.Position = UDim2.fromOffset(settings[key] and 21 or 3, 3)
    knob.BackgroundColor3 = Color3.new(1, 1, 1)
    knob.Parent = btn
    local kc = Instance.new("UICorner"); kc.CornerRadius = UDim.new(1, 0); kc.Parent = knob
    btn.MouseButton1Click:Connect(function()
        settings[key] = not settings[key]
        TweenService:Create(btn, TweenInfo.new(0.15),
            { BackgroundColor3 = settings[key] and UI.accent or UI.muted }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15),
            { Position = UDim2.fromOffset(settings[key] and 21 or 3, 3) }):Play()
        saveKey(key)
        self:onChange(key, settings[key])
    end)
    return row
end

function GUI:_select(parent, key, labelText, options)
    local row = self:_frame(parent, { Size = UDim2.new(1, 0, 0, 52), BackgroundTransparency = 1 })
    row.UIStroke.Transparency = 1
    local lbl = self:_label(row, labelText, 12, UI.muted)
    lbl.Size = UDim2.new(1, 0, 0, 16)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 30)
    btn.Position = UDim2.fromOffset(0, 20)
    btn.BackgroundColor3 =

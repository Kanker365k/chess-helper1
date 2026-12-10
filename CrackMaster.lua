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
    btn.BackgroundColor3 = UI.bg
 btn.TextColor3 = UI.text
    btn.Font = Enum.Font.GothamMedium
    btn.TextSize = 12
    btn.Text = tostring(settings[key] or "")
    btn.Parent = row
    local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 6); c.Parent = btn
    local s = Instance.new("UIStroke"); s.Color = UI.border; s.Parent = btn

    local menu = self:_frame(self.gui, {
        Size = UDim2.new(0, btn.AbsoluteSize.X, 0, #options * 26),
        Visible = false, ZIndex = 20,
    })
    local i = 0
    for _, opt in ipairs(options) do
        local ob = Instance.new("TextButton")
        ob.Size = UDim2.new(1, 0, 0, 26)
        ob.Position = UDim2.fromOffset(0, i * 26)
        ob.BackgroundTransparency = 1
        ob.TextXAlignment = Enum.TextXAlignment.Left
        ob.PaddingLeft = UDim.new(0, 8)
        ob.Font = Enum.Font.Gotham
        ob.TextSize = 12
        ob.TextColor3 = UI.text
        ob.Text = tostring(opt)
        ob.Parent = menu
        i = i + 1
        ob.MouseButton1Click:Connect(function()
            settings[key] = opt
            btn.Text = tostring(opt)
            menu.Visible = false
            saveKey(key)
            self:onChange(key, opt)
        end)
    end

    btn.MouseButton1Click:Connect(function()
        if menu.Visible then menu.Visible = false; return end
        local p = btn.AbsolutePosition
        menu.Position = UDim2.fromOffset(p.X, p.Y + btn.AbsoluteSize.Y + 2)
        menu.Size = UDim2.new(0, btn.AbsoluteSize.X, 0, #options * 26)
        menu.Visible = true
    end)
    return row
end

function GUI:_slider(parent, key, labelText, min, max, step)
    local row = self:_frame(parent, { Size = UDim2.new(1, 0, 0, 46), BackgroundTransparency = 1 })
    row.UIStroke.Transparency = 1
    local lbl = self:_label(row, labelText .. ": " .. tostring(settings[key]), 12, UI.muted)
    lbl.Size = UDim2.new(1, 0, 0, 16)
    local bar = Instance.new("Frame")
    bar.Size = UDim2.new(1, 0, 0, 4)
    bar.Position = UDim2.fromOffset(0, 28)
    bar.BackgroundColor3 = UI.muted
    bar.Parent = row
    local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(1, 0); bc.Parent = bar
    local fill = Instance.new("Frame")
    fill.Size = UDim2.fromScale((settings[key] - min) / (max - min), 1)
    fill.BackgroundColor3 = UI.accent
    fill.BorderSizePixel = 0
    fill.Parent = bar
    local fc = Instance.new("UICorner"); fc.CornerRadius = UDim.new(1, 0); fc.Parent = fill
    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(12, 12)
    knob.Position = UDim2.new(fill.Size.X.Scale, -6, 0.5, -6)
    knob.BackgroundColor3 = UI.text
    knob.Parent = bar
    local kc = Instance.new("UICorner"); kc.CornerRadius = UDim.new(1, 0); kc.Parent = knob

    local dragging = false
    bar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
        end
    end)
    bar.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    RunService.RenderStepped:Connect(function()
        if not dragging then return end
        local mx = UserInputService:GetMouseLocation().X
        local p = math.clamp((mx - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
        local v = min + math.floor(p * (max - min) / step + 0.5) * step
        v = math.clamp(v, min, max)
        settings[key] = v
        lbl.Text = labelText .. ": " .. tostring(v)
        fill.Size = UDim2.fromScale((v - min) / (max - min), 1)
        knob.Position = UDim2.new(fill.Size.X.Scale, -6, 0.5, -6)
        self:onChange(key, v)
    end)
    local conn = nil
    return row, function() if conn then conn:Disconnect() end end
end

function GUI:build()
    local panel = self:_frame(self.gui, {
        Size = UDim2.fromOffset(320, 520),
        Position = UDim2.new(1, -20, 0, 20),
        AnchorPoint = Vector2.new(1, 0),
    })
    self.panel = panel

    local title = self:_frame(panel, { Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1 })
    title.UIStroke.Transparency = 1
    local t = self:_label(title, "\u{265F} ChessHelper", 16)
    t.Size = UDim2.new(1, -60, 1, 0)
    t.Position = UDim2.fromOffset(12, 0)
    t.Font = Enum.Font.GothamBold
    local close = Instance.new("TextButton")
    close.Size = UDim2.fromOffset(28, 28)
    close.Position = UDim2.new(1, -34, 0, 6)
    close.BackgroundColor3 = UI.card
    close.Text = "-"
    close.TextColor3 = UI.text
    close.Font = Enum.Font.GothamBold
    close.TextSize = 16
    close.Parent = title
    local cc = Instance.new("UICorner"); cc.CornerRadius = UDim.new(0, 6); cc.Parent = close
    close.MouseButton1Click:Connect(function() self:setCollapsed(not self.collapsed) end)

    local tabs = self:_frame(panel, { Size = UDim2.new(1, -16, 0, 30), Position = UDim2.fromOffset(8, 44), BackgroundTransparency = 1 })
    tabs.UIStroke.Transparency = 1
    local tabList = { "engine", "human", "visuals", "settings" }
    self.tabButtons = {}
    for i, name in ipairs(tabList) do
        local b = Instance.new("TextButton")
        b.Size = UDim2.new(0.25, -2, 1, 0)
        b.Position = UDim2.new((i - 1) * 0.25, 0, 0, 0)
        b.BackgroundColor3 = i == 1 and UI.accent or UI.card
        b.Font = Enum.Font.GothamMedium
        b.TextSize = 11
        b.TextColor3 = UI.text
        b.Text = name:gsub("^%l", string.upper)
        b.Parent = tabs
        local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 6); c.Parent = b
        b.MouseButton1Click:Connect(function()
            self.tab = name
            for k, other in pairs(self.tabButtons) do
                other.BackgroundColor3 = (k == name) and UI.accent or UI.card
            end
            self:render()
        end)
        self.tabButtons[name] = b
    end

    self.content = self:_frame(panel, {
        Size = UDim2.new(1, -20, 1, -140),
        Position = UDim2.fromOffset(10, 82),
        BackgroundTransparency = 1,
    })
    self.content.UIStroke.Transparency = 1
    local scroll = Instance.new("ScrollingFrame")
    scroll.Size = UDim2.fromScale(1, 1)
    scroll.BackgroundTransparency = 1
    scroll.BorderSizePixel = 0
    scroll.ScrollBarThickness = 4
    scroll.CanvasSize = UDim2.new()
    scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
    scroll.Parent = self.content

    self.status = self:_frame(panel, {
        Size = UDim2.new(1, -20, 0, 28),
        Position = UDim2.new(0, 10, 1, -34),
    })
    self.statusLbl = self:_label(self.status, "Ready", 11, UI.muted)
    self.statusLbl.Size = UDim2.new(1, -8, 1, 0)
    self.statusLbl.Position = UDim2.fromOffset(8, 0)

    self:render()
end

function GUI:setCollapsed(v)
    self.collapsed = v
    TweenService:Create(self.panel, TweenInfo.new(0.2),
        { Size = v and UDim2.fromOffset(320, 40) or UDim2.fromOffset(320, 520) }):Play()
    self.content.Visible = not v
    self.status.Visible = not v
end

function GUI:render()
    local scroll = self.content:FindFirstChildOfClass("ScrollingFrame")
    if not scroll then return end
    for _, c in ipairs(scroll:GetChildren()) do
        if not c:IsA("UIStroke") then c:Destroy() end
    end
    local y = 0
    local function add(child)
        child.Position = UDim2.fromOffset(0, y)
        child.Parent = scroll
        y = y + child.Size.Y.Offset + 6
    end

    if self.tab == "engine" then
        add(self:_select(scroll, "engineMode", "Engine", { "cloud", "local", "book" }))
        add(self:_slider(scroll, "depth", "Depth", 8, 24, 1))
        add(self:_toggle(scroll, "autoRun", "Auto-run"))
        add(self:_toggle(scroll, "autoMove", "Auto-move"))
        add(self:_toggle(scroll, "PONDER", "Ponder"))
        add(self:_toggle(scroll, "openingBook", "Opening book"))
    elseif self.tab == "human" then
        add(self:_toggle(scroll, "humanMode", "Human-like"))
        add(self:_select(scroll, "humanPreset", "Preset",
            { "beginner","novice","casual","intermediate","club","expert","master","hikaru","gm","stealth" }))
    elseif self.tab == "visuals" then
        add(self:_select(scroll, "visualType", "Arrow type", { "arrow", "outline", "nativeArrow" }))
        add(self:_toggle(scroll, "showEvalBar", "Eval bar"))
        add(self:_toggle(scroll, "showPVArrows", "PV chain"))
        add(self:_toggle(scroll, "moveGrading", "Grade moves"))
        add(self:_slider(scroll, "pvDepth", "PV depth", 1, 5, 1))
    elseif self.tab == "settings" then
        add(self:_toggle(scroll, "silentMode", "Silent mode"))
        add(self:_toggle(scroll, "streamerMode", "Streamer mode"))
    end
end

function GUI:setStatus(text, color)
    if self.statusLbl then
        self.statusLbl.Text = text
        self.statusLbl.TextColor3 = color or UI.muted
    end
end

function GUI:onChange(key, val)
    if key == "autoRun" and not val then Cancel:request() end
    if key == "PONDER" then CFG.PONDER = val end
    if key == "depth" then CFG.DEPTH = val end
end

--============================================================
-- BOOTSTRAP
--============================================================
task.spawn(function()
    local mod = findModule("ReviewEngine")
    if not mod then return warn("[ChessHelper] ReviewEngine not found") end
    local ok, REmod = pcall(require, mod)
    if not ok then return warn("[ChessHelper] ReviewEngine failed: " .. tostring(REmod)) end
    RE = REmod

    local bm = findModule("OpeningBook")
    if bm then
        local okb, bmod = pcall(require, bm)
        book = okb and bmod or nil
    end

    local api = Players.LocalPlayer:WaitForChild("PlayerGui")
        :WaitForChild("Board2DApi", 60)
    if not api then return warn("[ChessHelper] Board2DApi not found") end
    Helper.api = api

    local gui = GUI.new()

    RE.newGame()
    local key, lastPly

    while Helper.alive do
        local okLoop, err = pcall(function()
            local s = api:Invoke("state")
            if not (s and s.board and s.status == "playing") then
                key = nil
                gui:setStatus("Waiting for game...", UI.muted)
                return draw(nil, nil, Players.LocalPlayer)
            end
            if not settings.autoRun then
                gui:setStatus("Auto-run off", UI.muted)
                return
            end

            local ply = s.ply or 0
            if lastPly and ply < lastPly then
                RE.newGame()
                Ponder:clear()
            end
            lastPly = ply

            local k = s.id .. ":" .. ply
            if k == key then return end
            draw(nil, s, Players.LocalPlayer)
            cur = s

            local hit = Ponder:tryHit(s, api)
            if hit then
                show(hit)
                key = k
                gui:setStatus("Ponder hit", UI.accent)
                return
            end

            gui:setStatus("Analysing...", UI.accent)
            local done, res = pcall(analyse, s, show, true)
            if not done then
                if type(res) ~= "table" or not res.stale then
                    warn("[ChessHelper] analyse: " .. tostring(res))
                    gui:setStatus("Error: " .. tostring(res), Color3.fromRGB(248, 81, 73))
                end
            else
                gui:setStatus("Ready", UI.muted)
            end
            if done or (type(res) == "table" and not res.stale) then key = k end

            if settings.moveGrading and done and res and res[1] then
                Grader:grade(s, res[1], function(label, loss)
                    gui:setStatus("Last move: " .. label .. " (" .. tostring(math.floor(loss)) .. "cp)", UI.text)
                end)
            end

            if done and CFG.PONDER and s.turn ~= s.color and res and res[1] then
                local a = res[1]
                local guess = { board = after(s.board, a.f, a.t, a.p), turn = -s.turn }
                Ponder:set(guess)
                local ok2, e2 = pcall(analyse, {
                    board = guess.board,
                    turn  = guess.turn,
                    color = s.color,
                    ply   = ply + 1,
                    last  = { from = a.f, to = a.t },
                }, function(l) guess.out = l end, false)
                if ok2 then
                    guess.done = true
                elseif type(e2) ~= "table" or not e2.stale then
                    warn("[ChessHelper] ponder: " .. tostring(e2))
                    Ponder:clear()
                end
            end
        end)

        if not okLoop then
            if type(err) ~= "table" or not err.stale then
                warn("[ChessHelper] loop: " .. tostring(err))
            end
        end
        task.wait(CFG.POLL)
    end
end)

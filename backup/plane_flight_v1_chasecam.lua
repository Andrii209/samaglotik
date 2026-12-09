--@name Plane: Flight
--@author samaglotik
--@shared

-------------------------------------------------------------------------------
-- САМОЛЁТ: физика на сервере, камера и HUD на клиенте. ОДИН чип.
--
-- Установка:
--   1. Положи этот код на процессор, включи "Client".
--   2. Провод [Plane] -> проп самолёта (или не надо, найдёт сам).
--   3. Привяжи starfall_hud к процессору (Use).
--   4. Сядь в кресло (провод [Seat] необязателен).
--
-- Управление (как в WT):
--   мышь   — куда лететь (курсор на экране)
--   SHIFT  — газ больше, CTRL — меньше
--
-- ФИЗИКА (настоящая, не имитация):
--   скорость — это вектор состояния, который меняется от сил:
--     тяга (вперёд) + гравитация (вниз) + подъёмная сила (вверх) + сопротивление
--   подъёмная сила ∝ v²  ->  нет скорости = нет подъёма = падаешь
--   сопротивление ∝ v²  ->  без газа скорость падает
--   на земле нет подъёма  ->  с места не взлететь
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- ПАРАМЕТРЫ (u/s; 1 u ≈ 0.0254 м)
-------------------------------------------------------------------------------
local CFG = {
	gravity    = 600,     -- ускорение свободного падения

	thrustMax  = 2600,    -- тяга на полном газу, u/s²
	throttleRate = 1.1,   -- ход газа, 1/с

	-- сопротивление: dragK * v². Подобрано так, что на полном газу vmax ≈ 4600
	dragK      = 2600 / (4600 * 4600),

	-- подъёмная сила: liftK * v². Подобрано так, что при vCruise = 2000
	-- подъём равен весу (самолёт держит высоту)
	vCruise    = 2000,
	liftK      = 600 / (2000 * 2000),
	liftMaxG   = 6,       -- предел перегрузки

	-- рули
	pitchRate  = 55,      -- град/с
	yawRate    = 55,
	rollRate   = 120,
	deadzone   = 1.0,     -- град, внутри не доворачиваем

	pitchMax   = 70,
	bankMax    = 75,

	-- земля
	onGroundEps = 12,
}

-------------------------------------------------------------------------------
-- Мелочи
-------------------------------------------------------------------------------
local clamp = math.clamp or function(v, a, b)
	if v < a then return a elseif v > b then return b end
	return v
end

local function valid(e)
	return e ~= nil and e.isValid ~= nil and e:isValid()
end

local function angDiff(a, b)
	return (a - b + 180) % 360 - 180
end

local function approach(cur, target, rate, dt)
	local d = target - cur
	local m = rate * dt
	if math.abs(d) <= m then return target end
	return cur + (d > 0 and m or -m)
end

-------------------------------------------------------------------------------
-- Разделение на сервер / клиент
-------------------------------------------------------------------------------
if SERVER then

	-----------------------------------------------------------------------------
	-- Серверное состояние
	-----------------------------------------------------------------------------
	local plane, phys, pilot, seat
	local planeIn, seatIn
	local nextFind = 0
	local throttle = 0

	-----------------------------------------------------------------------------
	-- Wire
	-----------------------------------------------------------------------------
	if wire then
		wire.adjustInputs(
			{ "Plane", "Seat" },
			{ "entity", "entity" },
			{ "Проп самолёта", "Кресло" }
		)
		wire.adjustOutputs(
			{ "Plane", "Speed", "SpeedKmh", "Altitude", "Vario", "Throttle",
			  "Pitch", "Roll", "Yaw", "Stall", "OnGround" },
			{ "entity", "number", "number", "number", "number", "number",
			  "number", "number", "number", "number", "number" },
			{ "Проп", "Скорость", "Скорость км/ч", "Высота", "Варио", "Газ",
			  "Тангаж", "Крен", "Курс", "Сваливание", "На земле" }
		)
	end

	-----------------------------------------------------------------------------
	-- Поиск
	-----------------------------------------------------------------------------
	local function physOf(e)
		if not valid(e) then return nil end
		local ok, p = pcall(function() return e:getPhysicsObject() end)
		if not ok or p == nil or p.isValid == nil or not p:isValid() then return nil end
		return p
	end

	local function findPlane()
		if physOf(planeIn) then return planeIn end
		local ok, near = pcall(function()
			return find.inSphere(chip():getPos(), 500, { chip() })
		end)
		if not ok or not near then return nil end
		local best, bm
		for _, e in ipairs(near) do
			if physOf(e) then
				local m = 0
				pcall(function() m = e:getMass() or 0 end)
				if best == nil or m > bm then best, bm = e, m end
			end
		end
		return best
	end

	local function findSeat()
		if valid(seatIn) then return seatIn end
		if not valid(plane) then return nil end
		local ok, near = pcall(function()
			return find.inSphere(plane:getPos(), 260, { chip(), plane })
		end)
		if not ok or not near then return nil end
		local fb
		for _, e in ipairs(near) do
			if valid(e) then
				local okC, cls = pcall(function() return e:getClass() end)
				if okC and type(cls) == "string" then
					if string.find(cls, "chair", 1, true) then return e end
					if string.find(cls, "vehicle", 1, true) then fb = fb or e end
				end
			end
		end
		return fb
	end

	local function findPilot()
		local o = owner()
		if not valid(o) then return nil end
		local okA, alive = pcall(function() return o:isAlive() end)
		if not okA or not alive then return nil end
		local ok, inV = pcall(function() return o:inVehicle() end)
		if not ok or not inV then return nil end
		local ok2, veh = pcall(function() return o:getVehicle() end)
		if not ok2 or not valid(veh) then return nil end
		if valid(seat) and veh == seat then return o end
		if valid(plane) then
			local ok3, d = pcall(function()
				return (veh:getPos() - plane:getPos()):getLength()
			end)
			if ok3 and d and d < 400 then return o end
		end
		return nil
	end

	-----------------------------------------------------------------------------
	-- attach / detach
	-----------------------------------------------------------------------------
	local function attach(ent)
		plane = ent
		phys = physOf(ent)
		throttle = 0
		pcall(function() phys:enableGravity(false) end)
		pcall(function() phys:setDamping(0, 0) end)
		pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)
		printConsole("Plane: готово. Мышь — куда лететь, SHIFT/CTRL — газ.")
		return true
	end

	local function detach()
		if valid(plane) then
			local p = physOf(plane)
			if p then
				pcall(function() p:enableGravity(true) end)
				pcall(function() p:setDamping(0.005, 0.01) end)
				pcall(function() p:setVelocity(Vector(0, 0, 0)) end)
			end
		end
		plane, phys, pilot = nil, nil, nil
		throttle = 0
	end

	if wire then
		hook.add("Input", "cfg", function(name, value)
			if name == "Plane" then planeIn = value nextFind = 0
			elseif name == "Seat" then seatIn = value nextFind = 0 end
		end)
	end

	-----------------------------------------------------------------------------
	-- ТИК (физика)
	-----------------------------------------------------------------------------
	local netAcc = 0

	hook.add("Tick", "flight", function()
		local now = timer.curtime()

		if now >= nextFind then
			nextFind = now + 1
			if not valid(plane) or not phys or not phys:isValid() then
				detach()
				local f = findPlane()
				if f then attach(f) end
			end
			seat = findSeat()
			pilot = findPilot()
		end

		if not valid(plane) or not phys or not phys:isValid() then return end

		local dt = game.getTickInterval()
		if not dt or dt <= 0 then dt = 1 / 66 end

		pcall(function() phys:wake() end)

		local flying = valid(pilot)

		-- ===== ввод ==========================================================
		local aimDir = nil
		local thrIn = 0
		if flying then
			local okA, av = pcall(function() return pilot:getAimVector() end)
			if okA and av then aimDir = av end
			local function key(k)
				local ok, v = pcall(function() return pilot:keyDown(k) end)
				return (ok and v) and 1 or 0
			end
			thrIn = key(IN_KEY.SPEED or IN_KEY.JUMP) - key(IN_KEY.WALK or IN_KEY.DUCK)
		end

		-- ===== газ ==========================================================
		if flying and thrIn > 0 then
			throttle = approach(throttle, 1, CFG.throttleRate, dt)
		else
			throttle = approach(throttle, 0, CFG.throttleRate, dt)
		end

		-- ===== земля ========================================================
		local pos = plane:getPos()
		local halfH = 45
		local okB, mn = pcall(function() return plane:getCollisionBounds() end)
		if okB and mn then halfH = clamp(math.abs(mn[3]), 24, 400) end
		local okT, tr = pcall(function()
			return trace.line(pos, pos - Vector(0, 0, halfH + CFG.onGroundEps), { plane })
		end)
		local onGround = (okT and tr and tr.Hit) and true or false

		-- ===== ОРИЕНТАЦИЯ (рули) ============================================
		local ang = plane:getAngles()
		local P, Y, Roll = ang[1], ang[2], ang[3]

		if flying and aimDir then
			local aimYaw = math.deg(math.atan2(aimDir[2], aimDir[1]))
			local aimPitch = -math.deg(math.asin(clamp(aimDir[3], -1, 1)))

			local yErr = angDiff(aimYaw, Y)
			local pErr = aimPitch - P

			if math.abs(yErr) > CFG.deadzone then
				Y = (Y + approach(0, yErr, CFG.yawRate, dt)) % 360
			end
			if math.abs(pErr) > CFG.deadzone then
				P = clamp(P + approach(0, pErr, CFG.pitchRate, dt), -CFG.pitchMax, CFG.pitchMax)
			end

			-- крен в сторону виража
			local wantBank = clamp(angDiff(aimYaw, Y) * 1.5, -CFG.bankMax, CFG.bankMax)
			Roll = approach(Roll, wantBank, CFG.rollRate, dt)
		else
			Roll = approach(Roll, 0, CFG.rollRate, dt)
			if not flying then
				P = approach(P, 0, CFG.pitchRate * 0.35, dt)
			end
		end

		pcall(function() phys:setAngles(Angle(P, Y, Roll)) end)
		pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

		-- ===== СИЛЫ (настоящая динамика) ====================================
		local V = plane:getVelocity()          -- мировой вектор скорости
		local newAng = Angle(P, Y, Roll)
		local fwd = newAng:getForward()
		local up = newAng:getUp()

		local vF = V:dot(fwd)                  -- скорость вдоль носа
		local vLen = V:getLength()

		-- 1) тяга вперёд
		local acc = fwd * (CFG.thrustMax * throttle)

		-- 2) гравитация
		acc = acc + Vector(0, 0, -CFG.gravity)

		-- 3) подъёмная сила: ∝ vF², действует вверх по нормали крыла.
		--    На земле подъёма нет. В вираже подъём частично уходит в поворот.
		if not onGround and vLen > 1 then
			local lift = CFG.liftK * vF * vF
			lift = lift / math.max(math.cos(math.rad(Roll)), 0.35)   -- в вираже нужен больше
			lift = math.min(lift, CFG.gravity * CFG.liftMaxG)
			acc = acc + up * lift
		end

		-- 4) сопротивление: ∝ v², против вектора скорости
		if vLen > 1 then
			acc = acc - V:getNormalized() * (CFG.dragK * vLen * vLen)
		end

		local newV = V + acc * dt

		-- земля: не проваливаемся, но и не взлетаем мгновенно
		if onGround then
			if newV[3] < 0 then newV[3] = 0 end
		end

		pcall(function() phys:setVelocity(newV) end)

		-- ===== телеметрия ===================================================
		netAcc = netAcc + dt
		if netAcc >= 0.05 then
			netAcc = 0
			local spd = newV:getLength()
			local vario = newV[3]
			local stall = clamp((CFG.vCruise * 0.7 - spd) / (CFG.vCruise * 0.7), 0, 1)

			local a = plane:getAngles()
			local p = plane:getPos()

			if wire then
				local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
				push("Plane", plane)
				push("Speed", spd)
				push("SpeedKmh", spd / 39.37 * 3.6)
				push("Altitude", p[3])
				push("Vario", vario)
				push("Throttle", throttle)
				push("Pitch", a[1])
				push("Roll", a[3])
				push("Yaw", a[2] % 360)
				push("Stall", stall)
				push("OnGround", onGround and 1 or 0)
			end

			local ply = owner()
			if valid(ply) then
				net.start("planefly")
				net.writeEntity(plane)
				net.writeFloat(spd)
				net.writeFloat(p[3])
				net.writeFloat(vario)
				net.writeFloat(throttle)
				net.writeFloat(stall)
				net.writeFloat(onGround and 1 or 0)
				net.send(ply)
			end
		end
	end)

	hook.add("deinitialize", "cleanup", function() detach() end)

	return
end

-------------------------------------------------------------------------------
-- =============================== КЛИЕНТ =====================================
-------------------------------------------------------------------------------
local plane
local spd, alt, vario, throttle, stall, onGround = 0, 0, 0, 0, 0, 0

net.receive("planefly", function()
	plane    = net.readEntity()
	spd      = net.readFloat()
	alt      = net.readFloat()
	vario    = net.readFloat()
	throttle = net.readFloat()
	stall    = net.readFloat()
	onGround = net.readFloat()
end)

-- КРИТИЧНО: без экранного курсора input.getCursorPos() всегда = центр экрана.
-- Именно из-за этого камера была "приклеена".
local cursorOn = false
local function setCursor(on)
	if cursorOn == on then return end
	cursorOn = on
	pcall(function() input.enableCursor(on) end)
end

-- если HUD уже привязан на момент запуска чипа — включаем курсор сразу
pcall(function()
	if render.isHUDActive() then setCursor(true) end
end)

hook.add("HUDConnected", "cursorOn", function() setCursor(true) end)
hook.add("HUDDisconnected", "cursorOff", function() setCursor(false) end)
hook.add("deinitialize", "cursorReset", function() setCursor(false) end)

-------------------------------------------------------------------------------
-- КАМЕРА
-------------------------------------------------------------------------------
local camYaw, camPitch = 0, 0
local sPos, sAng
local lastMx, lastMy

hook.add("CalcView", "cam", function()
	if not plane or not plane:isValid() then return end

	local dt = timer.frametime()
	if not dt or dt <= 0 then dt = 0.015 end

	-- курсор двигает обзор (теперь он реально двигается)
	local mx, my = 0, 0
	pcall(function() mx, my = input.getCursorPos() end)
	local W, H = render.getResolution()

	if W and W > 0 then
		if lastMx then
			local dx = (mx - lastMx) / W
			local dy = (my - lastMy) / H
			camYaw = camYaw - dx * 260 * dt
			camPitch = clamp(camPitch - dy * 200 * dt, -50, 50)
		end
		lastMx, lastMy = mx, my

		-- плавный автовозврат, чтобы самолёт не терялся из вида
		camYaw = camYaw * (1 - math.min(1, 1.2 * dt))
		camPitch = camPitch * (1 - math.min(1, 1.2 * dt))
	end

	local base = plane:getAngles()
	local targetAng = Angle(-5 + camPitch, base[2] + camYaw, 0)

	local fwd = Angle(0, targetAng[2], 0):getForward()
	local wantPos = plane:getPos() - fwd * 520 + Vector(0, 0, 190)

	if not sPos then sPos, sAng = wantPos, targetAng end

	local k = 1 - math.exp(-9 * dt)
	sPos = Vector(
		sPos[1] + (wantPos[1] - sPos[1]) * k,
		sPos[2] + (wantPos[2] - sPos[2]) * k,
		sPos[3] + (wantPos[3] - sPos[3]) * k
	)

	local k2 = 1 - math.exp(-12 * dt)
	sAng = Angle(
		sAng[1] + (targetAng[1] - sAng[1]) * k2,
		sAng[2] + (((targetAng[2] - sAng[2] + 180) % 360) - 180) * k2,
		0
	)

	return { origin = sPos, angles = sAng, fov = 85 }
end)

-------------------------------------------------------------------------------
-- HUD
-------------------------------------------------------------------------------
local COL = {
	pri   = Color(120, 235, 255, 245),
	dim   = Color(150, 180, 200, 160),
	warn  = Color(255, 180, 60, 245),
	bad   = Color(255, 75, 65, 245),
	white = Color(235, 246, 255, 240),
	black = Color(0, 0, 0, 130),
}
local FBIG = "DermaLarge"
local FMID = "Trebuchet24"
local FSM  = "Trebuchet18"

local function txt(s, x, y, font, col, align)
	render.setFont(font)
	render.setColor(COL.black)
	render.drawText(x + 1, y + 1, s, align)
	render.setColor(col)
	render.drawText(x, y, s, align)
end

hook.add("drawhud", "hud", function()
	if not render.isHUDActive() then return end
	local W, H = render.getResolution()
	if not W or W <= 0 then return end

	local cx, cy = W * 0.5, H * 0.5

	-- ===== прицел (центр) =====
	render.setColor(COL.pri)
	render.drawCircle(cx, cy, 40)
	render.drawCircle(cx, cy, 34)
	render.drawLine(cx - 56, cy, cx - 44, cy)
	render.drawLine(cx + 44, cy, cx + 56, cy)
	render.drawLine(cx, cy - 56, cx, cy - 44)
	render.drawLine(cx, cy + 44, cx, cy + 56)
	render.setColor(COL.white)
	render.drawFilledCircle(cx, cy, 1.5)

	-- ===== горизонт =====
	if plane and plane:isValid() then
		local a = plane:getAngles()
		local pitch = clamp(a[1], -45, 45)
		local bank = a[3]
		local yOff = pitch * 3.0

		-- линия горизонта, наклонённая по крену
		local br = math.rad(-bank)
		local len = 240
		local dx, dy = math.cos(br) * len, math.sin(br) * len
		render.setColor(Color(120, 220, 255, 90))
		render.drawLine(cx - dx, cy + yOff - dy, cx + dx, cy + yOff + dy)

		-- шкала крена сверху
		render.setColor(Color(255, 200, 90, 170))
		local sx = cx + math.sin(math.rad(bank)) * 120
		render.drawLine(cx, cy - 150, cx, cy - 130)
		render.drawLine(cx, cy - 140, sx, cy - 140)
	end

	-- ===== скорость (слева) =====
	txt(math.round(spd / 39.37 * 3.6), cx - 260, cy - 20, FBIG, COL.white, TEXT_ALIGN.RIGHT)
	txt("км/ч", cx - 258, cy + 14, FSM, COL.dim, TEXT_ALIGN.RIGHT)

	-- ===== высота (справа) =====
	txt(math.round(alt / 39.37), cx + 260, cy - 20, FBIG, COL.white, TEXT_ALIGN.LEFT)
	txt("м", cx + 262, cy + 14, FSM, COL.dim, TEXT_ALIGN.LEFT)

	-- ===== вариометр =====
	local vn = clamp(vario / 600, -1, 1)
	local bx, by, bh = cx + 320, cy - 60, 120
	render.setColor(Color(40, 55, 65, 140))
	render.drawRect(bx, by, 6, bh)
	render.setColor(vn >= 0 and COL.pri or COL.warn)
	if vn >= 0 then
		render.drawRect(bx, by + bh * 0.5 - math.abs(vn) * bh * 0.5, 6, math.abs(vn) * bh * 0.5)
	else
		render.drawRect(bx, by + bh * 0.5, 6, math.abs(vn) * bh * 0.5)
	end

	-- ===== газ (внизу) =====
	local gw = 300
	render.setColor(Color(35, 45, 55, 150))
	render.drawRect(cx - gw * 0.5, H - 70, gw, 7)
	render.setColor(COL.pri)
	render.drawRect(cx - gw * 0.5, H - 70, gw * clamp(throttle, 0, 1), 7)
	txt(math.round(throttle * 100) .. "%", cx, H - 56, FSM, COL.dim, TEXT_ALIGN.CENTER)

	-- ===== статусы =====
	if onGround > 0.5 then
		txt("GROUND", cx, cy + 90, FSM, COL.dim, TEXT_ALIGN.CENTER)
	end
	if stall > 0.35 and math.floor(timer.curtime() * 3.5) % 2 == 0 then
		txt("STALL", cx, cy + 130, FBIG, COL.bad, TEXT_ALIGN.CENTER)
	end

	if not plane or not plane:isValid() then
		if math.floor(timer.curtime() * 2) % 2 == 0 then
			txt("нет связи с самолётом", cx, cy - 180, FSM, COL.warn, TEXT_ALIGN.CENTER)
		end
	end
end)

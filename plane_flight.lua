--@name Plane: Flight (F-14B port)
--@author samaglotik
--@shared

-------------------------------------------------------------------------------
-- ПОРТ E2 "Leningrad's Flight F-14B Bombcat" на StarfallEx.
--
-- ЧТО ПЕРЕНЕСЕНО ИЗ E2:
--   EnginePower / AccelInc / DecelInc / RotationMin-MaxSpeed / LiftFactor /
--   MinLift / AirBreakThrottle / AfterBurnerLimit / RotatePower / RotateDamper /
--   ThrustDamper / RollSpeed — все настройки на своих местах.
--
-- ЧТО ЗАМЕНЕНО (устарело в 2026):
--   holoCreate/holoParent/holoAng(2)  -> не нужно: камеру делаем через CalcView,
--                                        костыль-холограмма для парента камеры
--                                        больше не требуется.
--   Cam["HitPos"] / Cam["CamAng"]     -> не нужно: в Starfall камера наша,
--                                        прицел = forward камеры.
--   applyAngForce + quat/inertia      -> прямое setAngles с ограничением
--                                        угловой скорости: в Starfall угловая
--                                        физика даёт непредсказуемые оси.
--   first()/dupefinished()+reset()    -> top-level код = инициализация,
--                                        хук "dupefinished" есть отдельно.
--   interval(100)                     -> hook Tick + game.getTickInterval().
--   findInSphere/findClipToPlayerProps-> find.inSphere (фильтр камеры не нужен,
--                                        своей камерой управляем сами).
--
-- ЧТО ДОБАВЛЕНО (просьбы):
--   * живее: выше ускорение рулей и тяга;
--   * скорость НЕ постоянная: в манёврах гасится индуцированным
--     сопротивлением (как в реальности), на прямом ходе восстанавливается.
--
-- УСТАНОВКА: процессор + галочка Client + привязанный starfall_hud.
-- Провода: [Plane] -> проп (необязательно), [Seat] -> кресло (необязательно).
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- НАСТРОЙКИ (значения из E2, где применимо)
-------------------------------------------------------------------------------
local CFG = {
	-- двигатель
	enginePower  = 1600,   -- E2: EnginePower
	accelInc     = 2,      -- E2: AccelInc (единиц газа за тик)
	decelInc     = 2,      -- E2: DecelInc
	afterburnerLimit = 85, -- E2: AfterBurnerLimit
	airbreakThrottle = 45, -- E2: AirBreakThrottle
	minLift      = 35,     -- E2: MinLift — ниже этого газа подъёмной силы нет

	-- подъём / вес
	liftFactor   = 40,     -- E2: LiftFactor
	gravity      = 600,
	liftMaxG     = 7,

	-- рули
	rotationMin  = 72,     -- E2: RotationMinSpeed, град/с
	rotationMax  = 75,     -- E2: RotationMaxSpeed
	rotatePower  = 1,      -- E2: RotatePower
	rollSpeed    = -180,   -- E2: RollSpeed

	-- сопротивление и манёвры (подобрано численной симуляцией)
	thrustDamper = 0.2,    -- E2: ThrustDamper
	dragLinear   = 0.10,   -- линейное сопротивление
	vCruise      = 2200,   -- крейсер на 100% газа
	inducedDrag  = 1.2,    -- манёвр гасит скорость (~51% в вираже)
	vDamp        = 2.2,    -- демпфирование вертикали (не разгоняемся вверх)

	-- камера
	camDist      = 800,    -- E2: Distance1
	camOffsetZ   = 130,    -- E2: Offset1 (0,0,130)
	camSens      = 0.35,
	fovDefault   = 82,     -- E2: FOV = 180 (у WireCamera другая шкала)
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

local function lerp(a, b, t)
	return a + (b - a) * clamp(t, 0, 1)
end

-------------------------------------------------------------------------------
-- ============================== СЕРВЕР ======================================
-------------------------------------------------------------------------------
if SERVER then

	local plane, phys, pilot, seat
	local planeIn, seatIn
	local nextFind = 0
	local throttle = 0

	-----------------------------------------------------------------------------
	if wire then
		wire.adjustInputs(
			{ "Plane", "Seat", "Active", "AirBreak", "Flaps", "Gear" },
			{ "entity", "entity", "number", "number", "number", "number" },
			{ "Проп", "Кресло", "Включить 1/0", "Воздушный тормоз", "Закрылки", "Шасси" }
		)
		wire.adjustOutputs(
			{ "Plane", "TargetAng", "Throttle", "AfterBurner", "Speed", "SpeedKmh",
			  "Altitude", "Vario", "Pitch", "Roll", "Yaw", "Stall", "OnGround", "CamState" },
			{ "entity", "angle", "number", "number", "number", "number",
			  "number", "number", "number", "number", "number", "number", "number", "number" },
			{ "Проп", "Целевой угол (E2)", "Газ", "Форсаж", "Скорость", "км/ч",
			  "Высота", "Варио", "Тангаж", "Крен", "Курс", "Сваливание", "На земле", "Камера 0/1/2" }
		)
	end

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

	local function attach(ent)
		plane = ent
		phys = physOf(ent)
		throttle = 0
		pcall(function() phys:enableGravity(false) end)
		pcall(function() phys:setDamping(0, 0) end)
		pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)
		printConsole("Plane: F-14B готов. Мышь — куда лететь, SHIFT/CTRL — газ.")
		return true
	end

	local function detach()
		if valid(plane) then
			local p = physOf(plane)
			if p then
				pcall(function() p:enableGravity(true) end)
				pcall(function() p:setDamping(0.005, 0.01) end)
				pcall(function() p:setAngleVelocity(Vector(0, 0, 0)) end)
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
	-- ТИК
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
		local aimDir, thrIn = nil, 0
		if flying then
			local okA, av = pcall(function() return pilot:getAimVector() end)
			if okA and av then aimDir = av end
			local function key(k)
				local ok, v = pcall(function() return pilot:keyDown(k) end)
				return (ok and v) and 1 or 0
			end
			thrIn = key(IN_KEY.SPEED or IN_KEY.JUMP) - key(IN_KEY.WALK or IN_KEY.DUCK)
		end

		-- ===== газ (E2: Throttle += W*AccelInc - S*DecelInc) ==================
		if flying and thrIn > 0 then
			throttle = clamp(throttle + CFG.accelInc, 0, 100)
		elseif flying and thrIn < 0 then
			throttle = clamp(throttle - CFG.decelInc, 0, 100)
		else
			throttle = approach(throttle, 0, 40, dt)
		end

		local afterburner = throttle > CFG.afterburnerLimit

		-- ===== земля ========================================================
		local pos = plane:getPos()
		local halfH = 45
		local okB, mn = pcall(function() return plane:getCollisionBounds() end)
		if okB and mn then halfH = clamp(math.abs(mn[3]), 24, 400) end
		local okT, tr = pcall(function()
			return trace.line(pos, pos - Vector(0, 0, halfH + 10), { plane })
		end)
		local onGround = (okT and tr and tr.Hit) and true or false

		-- ===== ОРИЕНТАЦИЯ (E2: TargetAng + applyAngForce) ===================
		local ang = plane:getAngles()
		local P, Y, Roll = ang[1], ang[2], ang[3]

		-- E2: RotationSpeed = lerp(min, max, 100-Throttle, 100)
		-- на малом газу рули слабее
		local rotSpeed = lerp(CFG.rotationMin, CFG.rotationMax, throttle / 100)

		local turnMag = 0
		if flying and aimDir then
			local aimYaw = math.deg(math.atan2(aimDir[2], aimDir[1]))
			local aimPitch = -math.deg(math.asin(clamp(aimDir[3], -1, 1)))

			local yErr = angDiff(aimYaw, Y)
			local pErr = aimPitch - P

			if math.abs(yErr) > 0.5 then
				Y = (Y + approach(0, yErr, rotSpeed, dt)) % 360
			end
			if math.abs(pErr) > 0.5 then
				P = clamp(P + approach(0, pErr, rotSpeed, dt), -80, 80)
			end

			-- автокрен в вираж (E2 делает это через Roll от yaw)
			local wantBank = clamp(angDiff(aimYaw, Y) * 1.8, -78, 78)
			Roll = approach(Roll, wantBank, 140, dt)

			-- сколько поворачиваем за тик — для индуцированного сопротивления
			turnMag = (math.abs(yErr) + math.abs(pErr)) / 90
		else
			Roll = approach(Roll, 0, 120, dt)
			if not flying then
				P = approach(P, 0, rotSpeed * 0.4, dt)
			end
		end

		pcall(function() phys:setAngles(Angle(P, Y, Roll)) end)
		pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

		-- ===== СИЛЫ ==========================================================
		-- E2: (Th + St + Lift) * mass, но с подъёмом, нормированным на крейсер
		-- (иначе подъём всегда > веса и самолёт улетает в космос).
		local V = plane:getVelocity()
		local newAng = Angle(P, Y, Roll)
		local up = newAng:getUp()

		local vLen = V:getLength()
		local vF = V:dot(newAng:getForward())

		-- тяга
		local acc = newAng:getForward() * (CFG.enginePower * (throttle / 100))

		-- сопротивление: линейное + квадратичное (баланс на vCruise)
		local kq = math.max(0, (CFG.enginePower - CFG.dragLinear * CFG.vCruise))
			/ (CFG.vCruise * CFG.vCruise)
		if vLen > 1 then
			acc = acc - V:getNormalized() * (CFG.dragLinear * vLen + kq * vLen * vLen)
		end

		-- ИНДУЦИРОВАННОЕ СОПРОТИВЛЕНИЕ: манёвр гасит скорость
		if vLen > 1 and turnMag > 0 then
			acc = acc - V:getNormalized() * (CFG.inducedDrag * turnMag * vLen)
		end

		-- подъём: на крейсере и полном газе ровно равен весу
		local lift
		if onGround then
			lift = 0
		elseif throttle > CFG.minLift and vLen > 1 then
			lift = CFG.gravity * (math.min(vLen / CFG.vCruise, 1.6) ^ 2) * (throttle / 100)
			lift = lift / math.max(math.cos(math.rad(Roll)), 0.4)
			lift = math.min(lift, CFG.gravity * CFG.liftMaxG)
		else
			lift = -65            -- E2: vec(0,0,-65) — падение
		end

		acc = acc + Vector(0, 0, -CFG.gravity)
		acc = acc + up * lift

		-- демпфирование вертикали: не даём бесконечно разгоняться вверх
		local vz = plane:getVelocity()[3]
		acc = acc - Vector(0, 0, vz * CFG.vDamp)

		local newV = V + acc * dt
		if onGround and newV[3] < 0 then newV[3] = 0 end

		-- предел скорости
		local spd = newV:getLength()
		if spd > 6000 then newV = newV:getNormalized() * 6000 end

		pcall(function() phys:setVelocity(newV) end)

		-- ===== телеметрия ===================================================
		netAcc = netAcc + dt
		if netAcc >= 0.05 then
			netAcc = 0
			local spd2 = newV:getLength()
			local a = plane:getAngles()
			local p = plane:getPos()
			local stall = clamp((900 - spd2) / 900, 0, 1)

			if wire then
				local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
				push("Plane", plane)
				push("TargetAng", Angle(P, Y, Roll))
				push("Throttle", throttle)
				push("AfterBurner", afterburner and 1 or 0)
				push("Speed", spd2)
				push("SpeedKmh", spd2 / 39.37 * 3.6)
				push("Altitude", p[3])
				push("Vario", newV[3])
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
				net.writeFloat(spd2)
				net.writeFloat(p[3])
				net.writeFloat(newV[3])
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
-- ============================== КЛИЕНТ ======================================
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

-- Без экранного курсора input.getCursorPos() всегда возвращает центр экрана.
local cursorOn = false
local function setCursor(on)
	if cursorOn == on then return end
	cursorOn = on
	pcall(function() input.enableCursor(on) end)
end

pcall(function()
	if render.isHUDActive() then setCursor(true) end
end)
hook.add("HUDConnected", "curOn", function() setCursor(true) end)
hook.add("HUDDisconnected", "curOff", function() setCursor(false) end)
hook.add("deinitialize", "curReset", function() setCursor(false) end)

-------------------------------------------------------------------------------
-- КАМЕРА
--
-- КЛЮЧЕВОЕ ОТЛИЧИЕ ОТ E2-порта в предыдущей версии:
-- камера имеет СВОЙ угол и НЕ привязана к носу самолёта. Мышь крутит её
-- независимо. Самолёт догоняет её направление. Именно поэтому видно, как
-- самолёт доворачивается — раньше камера ехала вместе с носом и разницы
-- в кадре не было (выглядело как «приклеенная»).
-------------------------------------------------------------------------------
local camYaw, camPitch = 0, 0
local camDist = CFG.camDist
local sPos, sAng
local lastMx, lastMy
local camMode = 0     -- E2: CamState 0 = третье лицо, 1/2 = кокпит

hook.add("CalcView", "cam", function()
	if not plane or not plane:isValid() then return end

	local dt = timer.frametime()
	if not dt or dt <= 0 then dt = 0.015 end

	-- мышь -> приращение угла камеры (не зависит от положения самолёта)
	local mx, my = 0, 0
	pcall(function() mx, my = input.getCursorPos() end)
	local W, H = render.getResolution()

	if W and W > 0 then
		if lastMx then
			local dx = (mx - lastMx) / W
			local dy = (my - lastMy) / H
			camYaw = camYaw - dx * 500 * CFG.camSens
			camPitch = clamp(camPitch - dy * 400 * CFG.camSens, -70, 70)
		end
		lastMx, lastMy = mx, my
	end

	-- E2: PrevWeapon / NextWeapon — зум
	pcall(function()
		if input.isKeyDown(KEY.N) then camDist = clamp(camDist * 1.02, 200, 2000) end
		if input.isKeyDown(KEY.M) then camDist = clamp(camDist * 0.98, 200, 2000) end
	end)

	local base = plane:getPos()

	if camMode == 0 then
		-- третье лицо: орбита вокруг пропа по УГЛУ КАМЕРЫ
		local dir = Angle(camPitch, camYaw, 0):getForward()
		local wantPos = base - dir * camDist + Vector(0, 0, CFG.camOffsetZ)
		local wantAng = Angle(camPitch, camYaw, 0)

		if not sPos then sPos, sAng = wantPos, wantAng end

		local k = 1 - math.exp(-10 * dt)
		sPos = Vector(
			sPos[1] + (wantPos[1] - sPos[1]) * k,
			sPos[2] + (wantPos[2] - sPos[2]) * k,
			sPos[3] + (wantPos[3] - sPos[3]) * k
		)
		local k2 = 1 - math.exp(-14 * dt)
		sAng = Angle(
			sAng[1] + (wantAng[1] - sAng[1]) * k2,
			sAng[2] + (((wantAng[2] - sAng[2] + 180) % 360) - 180) * k2,
			0
		)
		return { origin = sPos, angles = sAng, fov = CFG.fovDefault }
	end

	-- кокпит (E2: Offset2/Offset3, Distance -3)
	local localPos = (camMode == 1) and Vector(0, -2, 32) or Vector(0, -2, 35)
	local eye = plane:localToWorld(localPos)
	return {
		origin = eye,
		angles = Angle(camPitch, camYaw, 0),
		fov = CFG.fovDefault,
	}
end)

-- переключение вида (E2: триггер CamMode)
hook.add("KeyPress", "camMode", function(ply, key)
	if ply ~= owner() then return end
	if key == KEY.C then
		camMode = (camMode + 1) % 3
	end
end)

-------------------------------------------------------------------------------
-- HUD
-------------------------------------------------------------------------------
local COL = {
	pri   = Color(120, 235, 255, 245),
	dim   = Color(150, 180, 200, 165),
	warn  = Color(255, 180, 60, 245),
	bad   = Color(255, 75, 65, 245),
	white = Color(235, 246, 255, 240),
	black = Color(0, 0, 0, 135),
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

	-- прицел
	render.setColor(COL.pri)
	render.drawCircle(cx, cy, 42)
	render.drawCircle(cx, cy, 35)
	render.drawLine(cx - 58, cy, cx - 45, cy)
	render.drawLine(cx + 45, cy, cx + 58, cy)
	render.drawLine(cx, cy - 58, cx, cy - 45)
	render.drawLine(cx, cy + 45, cx, cy + 58)
	render.setColor(COL.white)
	render.drawFilledCircle(cx, cy, 1.5)

	-- горизонт по тангажу и крену самолёта
	if plane and plane:isValid() then
		local a = plane:getAngles()
		local pitch = clamp(a[1], -45, 45)
		local bank = a[3]
		local yOff = pitch * 3.0
		local br = math.rad(-bank)
		local len = 250
		local dx, dy = math.cos(br) * len, math.sin(br) * len
		render.setColor(Color(120, 220, 255, 95))
		render.drawLine(cx - dx, cy + yOff - dy, cx + dx, cy + yOff + dy)

		-- шкала крена
		render.setColor(Color(255, 200, 90, 175))
		render.drawLine(cx, cy - 155, cx, cy - 132)
		local sx = cx + math.sin(math.rad(bank)) * 120
		render.drawLine(cx, cy - 143, sx, cy - 143)
	end

	txt(math.round(spd / 39.37 * 3.6), cx - 265, cy - 22, FBIG, COL.white, TEXT_ALIGN.RIGHT)
	txt("км/ч", cx - 263, cy + 12, FSM, COL.dim, TEXT_ALIGN.RIGHT)

	txt(math.round(alt / 39.37), cx + 265, cy - 22, FBIG, COL.white, TEXT_ALIGN.LEFT)
	txt("м", cx + 267, cy + 12, FSM, COL.dim, TEXT_ALIGN.LEFT)

	-- вариометр
	local vn = clamp(vario / 700, -1, 1)
	local bx, by, bh = cx + 330, cy - 65, 130
	render.setColor(Color(40, 55, 65, 145))
	render.drawRect(bx, by, 6, bh)
	render.setColor(vn >= 0 and COL.pri or COL.warn)
	if vn >= 0 then
		render.drawRect(bx, by + bh * 0.5 - math.abs(vn) * bh * 0.5, 6, math.abs(vn) * bh * 0.5)
	else
		render.drawRect(bx, by + bh * 0.5, 6, math.abs(vn) * bh * 0.5)
	end

	-- газ + форсаж
	local gw = 320
	render.setColor(Color(35, 45, 55, 155))
	render.drawRect(cx - gw * 0.5, H - 76, gw, 7)
	render.setColor(throttle > 85 and COL.bad or COL.pri)
	render.drawRect(cx - gw * 0.5, H - 76, gw * clamp(throttle / 100, 0, 1), 7)
	txt(math.round(throttle) .. "%", cx, H - 62, FSM, COL.dim, TEXT_ALIGN.CENTER)
	if throttle > 85 then
		txt("A/B", cx + gw * 0.5 + 26, H - 78, FMID, COL.bad, TEXT_ALIGN.LEFT)
	end

	if onGround > 0.5 then
		txt("GROUND", cx, cy + 92, FSM, COL.dim, TEXT_ALIGN.CENTER)
	end
	if stall > 0.35 and math.floor(timer.curtime() * 3.5) % 2 == 0 then
		txt("STALL", cx, cy + 132, FBIG, COL.bad, TEXT_ALIGN.CENTER)
	end

	if not plane or not plane:isValid() then
		if math.floor(timer.curtime() * 2) % 2 == 0 then
			txt("нет связи с самолётом", cx, cy - 185, FSM, COL.warn, TEXT_ALIGN.CENTER)
		end
	end
end)

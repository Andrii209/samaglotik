--@name Plane: Flight
--@author samaglotik
--@shared

-------------------------------------------------------------------------------
-- ПОЛЁТ ПРОПА — серверная половина.
--
-- Что делает:
--   * двигает ОДИН проп (никакой аэродинамики);
--   * плавно: разгон/торможение с инерцией, поворот с ограничением угловой
--     скорости, никаких рывков;
--   * управление само включается, когда владелец чипа садится в кресло;
--   * шлёт владельцу позицию/углы, чтобы клиентская половина сделала камеру.
--
-- ПОДКЛЮЧЕНИЕ (провода):
--   [Plane] -> проп самолёта
--   [Seat]  -> кресло (опционально; без него ищет кресло рядом с пропом)
--
-- УПРАВЛЕНИЕ (когда сидишь в кресле):
--   W / S   — нос вниз / вверх
--   A / D   — крен влево / вправо
--   мышь    — доворот носа за взглядом
--   SHIFT   — быстрее, CTRL — медленнее
--
-- Пока владелец НЕ в кресле — самолёт стоит на месте.
-------------------------------------------------------------------------------

if SERVER then

-------------------------------------------------------------------------------
-- Настройки (правь тут, без проводов)
-------------------------------------------------------------------------------
local CFG = {
	speedIdle   = 0,      -- скорость в покое
	speedMin    = 300,    -- с какой скорости начинается полёт
	speedMax    = 4000,   -- предел
	speedAccel  = 700,    -- разгон/торможение, u/s^2

	pitchMax    = 55,     -- предел тангажа, град
	pitchRate   = 45,     -- скорость тангажа, град/с
	bankMax     = 70,     -- предел крена, град
	bankRate    = 90,     -- скорость крена, град/с
	bankReturn  = 2.0,    -- возврат крена к 0 без ввода

	smooth      = 6,      -- плавность доворота к цели
	mouseGain   = 0.35,   -- насколько мышь вмешивается поверх клавиш

	groundClear = 90,     -- ниже этой высоты не пускаем вниз
}

-------------------------------------------------------------------------------
local st = {
	pitch = 0, yaw = 0, bank = 0,
	speed = CFG.speedIdle,
}

local plane, phys, seat, seatIn, planeIn, pilot
local nextFind = 0

-------------------------------------------------------------------------------
-- Wire
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Plane", "Seat" },
		{ "entity", "entity" },
		{ "Проп самолёта", "Кресло (иначе найдётся рядом)" }
	)
end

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

local function physOf(e)
	if not valid(e) then return nil end
	local ok, p = pcall(function() return e:getPhysicsObject() end)
	if not ok or p == nil or p.isValid == nil or not p:isValid() then return nil end
	return p
end

-- плавное приближение к цели: не зависит от FPS, без рывков
local function approach(cur, target, rate, dt)
	local d = target - cur
	local maxStep = rate * dt
	if math.abs(d) <= maxStep then return target end
	return cur + (d > 0 and maxStep or -maxStep)
end

-------------------------------------------------------------------------------
-- Поиск пропа и кресла
-------------------------------------------------------------------------------
local function findPlane()
	if physOf(planeIn) then return planeIn end

	local ok, near = pcall(function()
		return find.inSphere(chip():getPos(), 500, { chip() })
	end)
	if not ok or not near then return nil end

	local best, bestMass
	for _, e in ipairs(near) do
		if physOf(e) then
			local m = 0
			pcall(function() m = e:getMass() or 0 end)
			if best == nil or m > bestMass then best, bestMass = e, m end
		end
	end
	return best
end

-- кресло: подключённое проводом, иначе ближайший vehicle к пропу
local function findSeat()
	if valid(seatIn) then return seatIn end
	if not valid(plane) then return nil end

	local ok, near = pcall(function()
		return find.inSphere(plane:getPos(), 250, { chip(), plane })
	end)
	if not ok or not near then return nil end

	-- в первую очередь настоящее кресло (gmod_chair), иначе любой vehicle
	local fallback
	for _, e in ipairs(near) do
		if valid(e) then
			local okC, cls = pcall(function() return e:getClass() end)
			if okC and type(cls) == "string" then
				if string.find(cls, "chair", 1, true) then return e end
				if string.find(cls, "vehicle", 1, true) then fallback = fallback or e end
			end
		end
	end
	return fallback
end

-- пилот = владелец чипа, сидящий в кресле
local function findPilot()
	local o = owner()
	if not valid(o) then return nil end
	local okAlive, alive = pcall(function() return o:isAlive() end)
	if not okAlive or not alive then return nil end
	local ok, inVeh = pcall(function() return o:inVehicle() end)
	if not ok or not inVeh then return nil end

	local ok2, veh = pcall(function() return o:getVehicle() end)
	if not ok2 or not valid(veh) then return nil end

	-- кресло должно быть тем самым (или тем, что привязано к пропу)
	if valid(seat) and veh == seat then return o end

	if valid(plane) then
		local ok3, d = pcall(function() return (veh:getPos() - plane:getPos()):getLength() end)
		if ok3 and d and d < 400 then return o end
	end
	return nil
end

-------------------------------------------------------------------------------
-- attach / detach
-------------------------------------------------------------------------------
local function attach(ent)
	plane = ent
	phys = physOf(ent)
	local a = ent:getAngles()
	st.pitch, st.yaw, st.bank = a[1], a[2], 0
	st.speed = CFG.speedIdle

	pcall(function() phys:enableGravity(false) end)
	pcall(function() phys:setDamping(0.2, 0.3) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	printConsole("Plane: проп найден. Сядь в кресло — включается управление.")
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
	st.speed = 0
end

-------------------------------------------------------------------------------
-- Входы
-------------------------------------------------------------------------------
if wire then
	hook.add("Input", "cfg", function(name, value)
		if name == "Plane" then
			planeIn = value
			nextFind = 0
		elseif name == "Seat" then
			seatIn = value
			nextFind = 0
		end
	end)
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local sendAcc = 0

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(plane) or not phys or not phys:isValid() then
			detach()
			local found = findPlane()
			if found then attach(found) end
		end
		seat = findSeat()
		pilot = findPilot()
	end

	if not valid(plane) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	pcall(function() phys:wake() end)

	local flying = valid(pilot)

	-- ===== ввод ============================================================
	local inPitch, inBank, inSpeed = 0, 0, 0

	if flying then
		local function key(k)
			local ok, v = pcall(function() return pilot:keyDown(k) end)
			return (ok and v) and 1 or 0
		end

		inPitch = key(IN_KEY.BACK) - key(IN_KEY.FORWARD)     -- W вверх, S вниз
		inBank  = key(IN_KEY.MOVERIGHT) - key(IN_KEY.MOVELEFT)
		inSpeed = key(IN_KEY.SPEED or IN_KEY.JUMP) - key(IN_KEY.WALK or IN_KEY.DUCK)
	end

	-- ===== скорость ========================================================
	local targetSpeed
	if flying then
		if inSpeed > 0 then
			targetSpeed = CFG.speedMax
		elseif inSpeed < 0 then
			targetSpeed = CFG.speedIdle
		else
			targetSpeed = math.max(st.speed, CFG.speedMin)   -- держим крейсер
		end
	else
		targetSpeed = CFG.speedIdle                           -- без пилота стоим
	end

	-- плавный разгон/торможение, а не мгновенная скорость
	st.speed = approach(st.speed, targetSpeed, CFG.speedAccel, dt)

	-- ===== ориентация ======================================================
	local targetPitch = 0
	local targetBank = 0

	if flying then
		-- клавиши задают цель, ограниченную пределами
		targetPitch = inPitch * CFG.pitchMax
		targetBank  = inBank * CFG.bankMax

		-- мышь мягко добавляет поверх клавиш (если клавиши молчат)
		if inPitch == 0 and inBank == 0 then
			local okA, aim = pcall(function() return pilot:getAimVector() end)
			if okA and aim then
				local aimYaw = math.deg(math.atan2(aim[2], aim[1]))
				local aimPitch = -math.deg(math.asin(clamp(aim[3], -1, 1)))
				targetPitch = aimPitch * CFG.mouseGain
				targetBank = clamp(angDiff(aimYaw, st.yaw) * 1.2, -CFG.bankMax, CFG.bankMax)
			end
		end
	end

	-- плавное движение к цели
	st.pitch = approach(st.pitch, clamp(targetPitch, -CFG.pitchMax, CFG.pitchMax),
		CFG.pitchRate, dt)
	st.bank = approach(st.bank, clamp(targetBank, -CFG.bankMax, CFG.bankMax),
		CFG.bankRate, dt)

	if not flying then
		-- без пилота выравниваемся
		st.pitch = approach(st.pitch, 0, CFG.pitchRate * 0.5, dt)
		st.bank = approach(st.bank, 0, CFG.bankReturn * 20, dt)
	end

	-- вираж возникает от крена (плавно, а не за счёт мыши)
	if st.speed > 100 then
		local turnRate = math.deg(math.atan(600 * math.tan(math.rad(st.bank)) / st.speed))
		st.yaw = (st.yaw + clamp(turnRate, -60, 60) * dt) % 360
	end

	-- ===== применяем =======================================================
	local ang = Angle(st.pitch, st.yaw, st.bank)
	pcall(function() phys:setAngles(ang) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	local vel = ang:getForward() * st.speed

	-- не закапываемся в землю
	local okP, pos = pcall(function() return plane:getPos() end)
	if okP and pos and pos[3] < CFG.groundClear and vel[3] < 0 then
		vel = Vector(vel[1], vel[2], 0)
	end

	pcall(function() phys:setVelocity(vel) end)

	-- ===== отдаём клиенту для камеры (20 Гц) =============================
	sendAcc = sendAcc + dt
	if sendAcc >= 0.05 then
		sendAcc = 0
		local ply = owner()
		if valid(ply) then
			net.start("plane_cam")
			net.writeEntity(plane)
			net.writeFloat(st.speed)
			net.send(ply)
		end
	end
end)

hook.add("deinitialize", "cleanup", function() detach() end)

else -- ======================= CLIENT =====================================
-- Плавная камера от хвоста пропа. Работает, если к чипу привязан starfall_hud.
-------------------------------------------------------------------------------

	local camPos, camAng, camFov
	local targetEnt

	-- плавное догоняние
	local function smooth(cur, target, k, dt)
		local f = 1 - math.exp(-k * dt)
		return cur + (target - cur) * f
	end

	net.receive("plane_cam", function()
		targetEnt = net.readEntity()
		net.readFloat() -- скорость (пока не используем)
	end)

	hook.add("CalcView", "cam", function(pos, ang, fov)
		if not targetEnt or not targetEnt:isValid() then return end

		local dt = timer.frametime()
		if not dt or dt <= 0 then dt = 0.015 end

		-- точка камеры в локальных координатах пропа: сзади и выше
		local localOffset = Vector(-420, 0, 120)
		local desiredPos = targetEnt:localToWorld(localOffset)

		-- смотрим немного вперёд от пропа, чтобы горизонт был стабильным
		local desiredAng = targetEnt:getAngles()

		if camPos == nil then
			camPos = desiredPos
			camAng = desiredAng
			camFov = 90
		end

		-- жёсткость: позиция мягче, угол жёстче (иначе тошнит)
		camPos = Vector(
			smooth(camPos[1], desiredPos[1], 6, dt),
			smooth(camPos[2], desiredPos[2], 6, dt),
			smooth(camPos[3], desiredPos[3], 6, dt)
		)
		camAng = Angle(
			smooth(camAng[1], desiredAng[1], 14, dt),
			smooth(camAng[2], desiredAng[2], 14, dt),
			smooth(camAng[3], desiredAng[3], 8, dt)
		)

		-- FOV от скорости: на разгоне чуть шире
		local spd = 0
		pcall(function() spd = targetEnt:getVelocity():getLength() end)
		local wantFov = 90 + math.clamp(spd / 4000, 0, 1) * 15
		camFov = smooth(camFov or 90, wantFov, 3, dt)

		return { origin = camPos, angles = camAng, fov = camFov }
	end)
end
